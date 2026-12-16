import AppKit
import SwiftUI

/// 测试用：NOTCH_WORKITEMS_TEST=unit|snap|real，必须配合 NOTCH_HOME 指到临时目录（里面要有 bin/workitems.py）。
///   unit：不连 Linky、不跑 AI：脚本出演示数据（NOTCH_WORKITEMS_FAKE=1），判断用假的；检查结论解析、合并排序、失败原因、notchctl issue 命令。
///   snap：不跑任何东西，用演示数据把页签各种样子渲染成图（NOTCH_WORKITEMS_SNAP=目录）。
///   real：真查 Linky（只读）+ 用「助手」现在的底层真判断一次，打印条数和各结论各几条（不打印具体内容）。
@MainActor
enum WorkItemsTest {
    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["NOTCH_HOME"], home.hasPrefix("/tmp") || home.hasPrefix("/private") || home.contains("/T/") else {
            print("[workitems] 要把 NOTCH_HOME 指到临时目录再跑"); done(2); return
        }
        ActionStore.shared.quiet = true
        TopicStore.shared.paused = true
        switch mode {
        case "unit": Task { done(await unit()) }
        case "snap": snaps(env["NOTCH_WORKITEMS_SNAP"] ?? home) { done(0) }
        case "real": Task { done(await real()) }
        default: print("[workitems] 不认识的模式 \(mode)"); done(2)
        }
    }

    static func unit() async -> Int32 {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        print("\n[结论解析]")
        let p = WorkItemJudge.parse("好的：\n{\"items\":[{\"code\":\"US-1\",\"verdict\":\"已完成\",\"reason\":\"已提测\"},{\"code\":\"BG-2\",\"verdict\":\"大概开发中吧\",\"reason\":\"\"},{\"code\":\"BG-3\",\"verdict\":\"不知道\",\"reason\":\"x\"}]}\n")
        ok("前后有别的文字也能取出 JSON", p["US-1"]?.verdict == "已完成" && p["US-1"]?.reason == "已提测")
        ok("结论里带了别的字，按四档认出来", p["BG-2"]?.verdict == "开发中")
        ok("四档以外的结论丢掉", p["BG-3"] == nil)
        ok("不是 JSON 就是空", WorkItemJudge.parse("我判断不了").isEmpty)
        let c = WorkItemJudge.compact(["id": "x", "url": "u", "code": "US-1", "mine": true, "created": false, "relations": [String](), "title": "t"])
        ok("给 AI 的事实去掉网址和内部编号、写成我处理/我提的", !c.contains("\"url\"") && !c.contains("\"id\"") && c.contains("我处理") && !c.contains("relations"), c)
        let sys = WorkItemJudge.system(AssistFiles.load("issue"))
        ok("判断用的是工作项 bot 的说明（含怎么判断进度）", sys.contains("工作项 bot") && sys.contains("怎么判断进度") && sys.contains("不要运行任何命令"))

        print("\n[工作项 bot 在名单里]")
        let spec = AssistFiles.load("issue")
        ok("说明文件读得到、内置、能力是 issue", spec?.builtin == true && spec?.caps == ["issue"] && spec?.name == "工作项 bot", "\(String(describing: spec))")
        ok("总管名单里有工作项 bot", AssistFiles.coordinator()?.contains("issue（工作项 bot，内置）") ?? false)
        ok("工作项 bot 跑 issue 命令自动允许", AssistPolicy.decide(HubPaths.cliCommand + " issue list", helper: "issue") == .allow)
        ok("别的 bot 跑 issue 命令要主人点头（该叫工作项 bot）", AssistPolicy.decide(HubPaths.cliCommand + " issue sync", helper: "note") == .ask)

        print("\n[同步：演示数据 + 假判断]")
        let s = WorkItemStore.shared
        let r0 = await Hub.handle("issue", "list", [:])
        ok("没同步过：issue list 说还没同步", ((r0["result"] as? [String: Any])?["message"] as? String)?.contains("还没同步过") ?? false, "\(r0)")
        s.fakeJudge = { facts in
            var o: [String: (verdict: String, reason: String)] = [:]
            for f in facts.dropLast() {   // 故意少给最后一条
                let st = (f["status"] as? String) ?? ""
                o[(f["code"] as? String) ?? ""] = (st.contains("提测") || st.contains("修复完成") ? "已完成" : st.contains("开发") ? "开发中" : "未开始", "按状态\(st)判断")
            }
            return o
        }
        s.sync()
        ok("点同步后在跑", s.syncing)
        s.sync()   // 正在同步再点不重复跑
        _ = await s.waitIdle(60)
        ok("同步做完", !s.syncing && s.result != nil, s.error ?? "")
        ok("演示数据 5 条都在", s.items.count == 5, "\(s.items.count)")
        ok("要关注的排在前面（开发中在已完成前）", (s.items.firstIndex { $0.verdict == "开发中" } ?? 99) < (s.items.firstIndex { $0.verdict == "已完成" } ?? -1))
        ok("我处理 / 我提的都带上", s.items.contains { $0.mine && $0.created } && s.items.contains { !$0.mine && $0.created } && s.items.contains { $0.mine && !$0.created })
        ok("少给的那条标判断不了并写明原因", s.items.contains { $0.verdict == "判断不了" && $0.reason.contains("没给结论") } && (s.error?.contains("1 条没给结论") ?? false), s.error ?? "")
        ok("结果存进文件，重开还在", FileManager.default.fileExists(atPath: WorkItemFiles.result) && WorkItemStore().items.count == 5)
        ok("每条都有网页地址", s.items.allSatisfy { $0.url.hasPrefix("https://") })

        print("\n[notchctl issue]")
        let r1 = await Hub.handle("issue", "list", ["verdict": "已完成"])
        let l1 = ((r1["result"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        ok("issue list --verdict 只列这一档", !l1.isEmpty && l1.allSatisfy { ($0["verdict"] as? String) == "已完成" }, "\(r1)")
        let counts = (r1["result"] as? [String: Any])?["counts"] as? [String: Int] ?? [:]
        ok("issue list 带各结论各几条和同步时间", counts.values.reduce(0, +) == 5 && !(((r1["result"] as? [String: Any])?["syncedAt"] as? String) ?? "").isEmpty)
        let r2 = await Hub.handle("issue", "show", ["code": "us-2026-000101"])
        let one = (r2["result"] as? [String: Any]) ?? [:]
        ok("issue show 带同步时查到的流转和评论", (one["transitions"] as? [String])?.count == 2 && (one["comments"] as? [String])?.isEmpty == false, "\(r2)")
        let r3 = await Hub.handle("issue", "show", ["code": "XX-1"])
        ok("issue show 对不上编号说原因", (r3["ok"] as? Bool) == false && "\(r3)".contains("没有 XX-1"))
        let r4 = await Hub.handle("issue", "sync", ["wait": 60])
        let o4 = (r4["result"] as? [String: Any]) ?? [:]
        ok("issue sync --wait 等做完并带回结果", (o4["started"] as? Bool) == true && (o4["syncing"] as? Bool) == false && ((o4["items"] as? [Any])?.count ?? 0) == 5, "\(r4)")

        print("\n[失败原因写在页签上，旧结果留着]")
        let script = WorkItemFiles.script
        let keep = (try? String(contentsOfFile: script, encoding: .utf8)) ?? ""
        try? "import json,sys\nprint(json.dumps({'error':'Linky 没登录或登录过期：在终端跑一次 linky login 再同步'},ensure_ascii=False))\nsys.exit(4)\n".write(toFile: script, atomically: true, encoding: .utf8)
        s.sync(); _ = await s.waitIdle(30)
        ok("脚本失败：页签写原因", s.error?.contains("linky login") ?? false, s.error ?? "")
        ok("脚本失败：上次的结果还在", s.items.count == 5)
        try? keep.write(toFile: script, atomically: true, encoding: .utf8)
        s.fakeJudge = { _ in [:] }
        s.sync(); _ = await s.waitIdle(30)
        ok("AI 一条都没给：Linky 照样更新，页签说 bot 没判断成", s.items.count == 5 && s.items.allSatisfy { $0.verdict == "判断不了" } && s.error != nil, s.error ?? "")
        s.fakeJudge = nil

        print("\n[workitems] unit：\(fails == 0 ? "全部通过" : "失败 \(fails) 项")")
        return fails == 0 ? 0 : 1
    }

    static func real() async -> Int32 {
        let s = WorkItemStore.shared
        let t0 = Date()
        print("[workitems] 真同步：底层 \(AssistantStore.shared.backend.label)")
        s.sync()
        var last = ""
        while s.syncing {
            if s.phase != last { last = s.phase; print("  · \(Int(Date().timeIntervalSince(t0)))s \(last)"); fflush(stdout) }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        print("[workitems] 用时 \(Int(Date().timeIntervalSince(t0))) 秒")
        if let e = s.error { print("[workitems] 提示：\(e)") }
        guard let r = s.result else { print("[workitems] 没有结果"); return 1 }
        print("[workitems] 一共查到 \(r.total) 条，已结束没列 \(r.excluded.values.reduce(0, +)) 条（\(r.excluded.map { "\($0.key) \($0.value)" }.sorted().joined(separator: "、"))），列出 \(r.items.count) 条")
        print("[workitems] 我处理 \(r.items.filter(\.mine).count)，我提的 \(r.items.filter(\.created).count)，两者都是 \(r.items.filter { $0.mine && $0.created }.count)")
        for v in WorkItemJudge.order { print("[workitems] \(v)：\(s.count(v))") }
        let types = Dictionary(grouping: r.items, by: \.typeName).mapValues(\.count)
        print("[workitems] 类型：" + types.map { "\($0.key) \($0.value)" }.sorted().joined(separator: "、"))
        let noReason = r.items.filter { $0.reason.isEmpty || $0.reason.contains("没给结论") }.count
        print("[workitems] 没给理由或没给结论的：\(noReason)")
        if let d = ProcessInfo.processInfo.environment["NOTCH_WORKITEMS_SNAP"] {
            await withCheckedContinuation { c in shot(d, "workitems-real.png") { c.resume() } }
        }
        return s.items.isEmpty ? 1 : 0
    }

    static func shot(_ dir: String, _ name: String, w: CGFloat = 690, h: CGFloat = 720, then: @escaping () -> Void) {
        let m = NotchModel(); m.tab = 7
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: m, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                print("[workitems] 截图 \(name)")
            }
            win.orderOut(nil)
            then()
        }
    }

    static func demo() -> WorkItemsResult {
        func it(_ code: String, _ title: String, _ type: String, _ st: String, _ mine: Bool, _ created: Bool, _ v: String, _ why: String) -> WorkItem {
            WorkItem(id: code, code: code, title: title, type: "", typeName: type, workspace: "示例工作区", status: st, statusCategory: "", mine: mine, created: created,
                     url: "https://linky.example.com/ui/issues/" + code, verdict: v, reason: why)
        }
        return WorkItemsResult(syncedAt: Date().addingTimeInterval(-3600), items: [
            it("US-2026-000102", "登录页加记住账号", "用户故事", "开发进行中", true, false, "开发中", "12-12 进入开发，Build 任务正在执行"),
            it("RQ-2026-000301", "首页加待办卡片", "需求", "开发中", true, true, "开发中", "关联的故事已提测，另一条还在开发"),
            it("BG-2026-000201", "保存时偶发提示网络错误", "缺陷", "待处理", false, true, "未开始", "还是待处理，没有流转、评论和 Build 任务"),
            it("BG-2026-000203", "导入模板下载后打不开", "缺陷", "已转故事", true, false, "判断不了", "已转成故事，看不出转过去的那条做到哪了"),
            it("US-2026-000101", "导出报表支持按月份筛选", "用户故事", "提测完成", true, true, "已完成", "12-10 流转到提测完成，评论写了已合入"),
            it("BG-2026-000202", "列表滚动到底不再加载", "缺陷", "修复完成", true, false, "已完成", "评论写了已修复并推送到测试分支"),
        ], total: 9, excluded: ["发布完成": 2, "已失效": 1], notes: ["没查代码：linky 命令行没有查 DevContext codegraph 的命令，进度只按 Linky 里的记录判断"], backend: "Kiro")
    }

    static func snaps(_ dir: String, done: @escaping () -> Void) {
        let s = WorkItemStore.shared
        s.setDemo(nil)
        shot(dir, "workitems-empty.png") {
            s.setDemo(demo(), syncing: true, phase: "工作项 bot 在判断进度（2/5 批，用 Kiro）")
            shot(dir, "workitems-syncing.png") {
                s.setDemo(demo())
                shot(dir, "workitems-done.png") {
                    s.setDemo(demo(), error: "同步失败：Linky 没登录或登录过期：在终端跑一次 linky login 再同步")
                    shot(dir, "workitems-error.png") { done() }
                }
            }
        }
    }
}
