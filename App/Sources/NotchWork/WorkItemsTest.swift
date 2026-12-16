import AppKit
import SwiftUI

/// 测试用：NOTCH_WORKITEMS_TEST=unit|snap|real，必须配合 NOTCH_HOME 指到临时目录（里面要有 bin/workitems.py）。
///   unit：不连 Linky、不跑 AI：脚本出演示数据（NOTCH_WORKITEMS_FAKE=1），判断和一键执行用假的；检查结论和分数解析、没变化的沿用、阈值、一键执行、失败原因、notchctl issue 命令。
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
        let p = WorkItemJudge.parse("好的：\n{\"items\":[{\"code\":\"US-1\",\"verdict\":\"已完成\",\"reason\":\"已提测\",\"score\":90,\"dims\":[25,25,20,10,10]},{\"code\":\"BG-2\",\"verdict\":\"大概开发中吧\",\"reason\":\"\",\"score\":99,\"dims\":[30,20,16,12,12],\"summary\":\"可以直接做\",\"needs\":[\"a\",\"b\",\"c\",\"d\"],\"basis\":[\"x\"]},{\"code\":\"BG-3\",\"verdict\":\"不知道\",\"reason\":\"x\"},{\"code\":\"US-4\",\"verdict\":\"未开始\",\"reason\":\"r\",\"score\":70,\"dims\":[20,20,15,10,10]}]}\n")
        ok("前后有别的文字也能取出 JSON", p["US-1"]?.verdict == "已完成" && p["US-1"]?.reason == "已提测")
        ok("结论里带了别的字，按四档认出来", p["BG-2"]?.verdict == "开发中")
        ok("四档以外的结论丢掉", p["BG-3"] == nil)
        ok("已完成的不打分", p["US-1"]?.score == nil && p["US-1"]?.dims == nil)
        ok("五项按满分夹住、总分不超过五项之和", p["BG-2"]?.dims == [25, 20, 16, 12, 12] && p["BG-2"]?.score == 85, "\(String(describing: p["BG-2"]))")
        ok("有封顶时总分可以低于五项之和（取 AI 给的）", p["US-4"]?.score == 70 && p["US-4"]?.dims?.reduce(0, +) == 75)
        ok("要补的信息最多 3 条", p["BG-2"]?.needs == ["a", "b", "c"] && p["BG-2"]?.summary == "可以直接做" && p["BG-2"]?.basis == ["x"])
        let f1: [String: Any] = ["code": "US-1", "status": "计划", "updatedAt": "2026-12-01 10:00", "comments": ["a"]]
        var f2 = f1; f2["updatedAt"] = "2026-12-02 10:00"
        var f3 = f1; f3["comments"] = ["a", "b"]
        ok("指纹：只有修改时间变不算变化，加了评论算", WorkItemJudge.fingerprint(f1) == WorkItemJudge.fingerprint(f2) && WorkItemJudge.fingerprint(f1) != WorkItemJudge.fingerprint(f3))
        ok("不是 JSON 就是空", WorkItemJudge.parse("我判断不了").isEmpty)
        let c = WorkItemJudge.compact(["id": "x", "url": "u", "code": "US-1", "mine": true, "created": false, "relations": [String](), "title": "t"])
        ok("给 AI 的事实去掉网址和内部编号、写成我处理/我提的", !c.contains("\"url\"") && !c.contains("\"id\"") && c.contains("我处理") && !c.contains("relations"), c)
        let sys = WorkItemJudge.system(AssistFiles.load("issue"))
        ok("判断用的是工作项能力的说明（含怎么判断进度、怎么打信心分）", sys.contains("工作项 bot") && sys.contains("怎么判断进度") && sys.contains("怎么打信心分") && sys.contains("不要运行任何命令") && sys.contains("目标与结果(25)"))

        print("\n[按工作区分组、组内按进度排]")
        func wi(_ code: String, _ ws: String, _ v: String, _ sc: Int?) -> WorkItem {
            var w = WorkItem(id: code, code: code, title: code, type: "", typeName: "", workspace: ws, status: "", statusCategory: "", mine: true, created: false, url: "", verdict: v, reason: "")
            w.score = sc; return w
        }
        let gs = WorkItemJudge.groups(WorkItemJudge.sort([wi("a", "乙", "未开始", 90), wi("b", "甲", "判断不了", nil), wi("c", "甲", "已完成", nil), wi("d", "甲", "开发中", 40),
                                                         wi("e", "甲", "开发中", 80), wi("f", "乙", "开发中", 10), wi("g", "", "未开始", 50)]))
        ok("条数多的工作区在前、没写工作区的单独一组", gs.map(\.workspace) == ["甲", "乙", "没写工作区"], "\(gs.map(\.workspace))")
        ok("组内：开发中、未开始、判断不了、已完成，同一档分高的在前", gs.first?.list.map(\.code) == ["e", "d", "b", "c"] && gs[1].list.map(\.code) == ["f", "a"], "\(gs.map { $0.list.map(\.code) })")
        let gs2 = WorkItemJudge.groups([wi("p", "丙", "已完成", nil), wi("q", "丙", "已完成", nil), wi("s", "丙", "已完成", nil), wi("u", "丁", "未开始", 10)])
        ok("工作区之间按没做完的条数排，已完成多的不往前挤", gs2.map(\.workspace) == ["丁", "丙"], "\(gs2.map(\.workspace))")

        print("\n[自动归档]")
        let now = Date()
        func ago(_ d: Double) -> String { WorkItemJudge.dayFmt.string(from: now.addingTimeInterval(-d * 86400)) }
        func done(_ up: String?, _ landed: Bool?, _ v: String = "已完成") -> WorkItem { var w = wi("x", "甲", v, nil); w.updatedAt = up; w.landed = landed; return w }
        ok("已完成、代码上了、8 天没处理 → 归档", done(ago(8), true).archived(now: now))
        ok("以前判断的没说代码上没上（按已完成的定义算上了）→ 归档", done(ago(8), nil).archived(now: now))
        ok("bot 说看不出代码上没上 → 不归档", !done(ago(8), false).archived(now: now))
        ok("6 天前还有处理 → 不归档（再有处理就回到列表）", !done(ago(6), true).archived(now: now))
        ok("变回没做完 → 不归档", !done(ago(30), nil, "开发中").archived(now: now))
        ok("没有更新时间 → 不归档", !done(nil, true).archived(now: now))
        let pj = WorkItemJudge.parse("{\"items\":[{\"code\":\"A\",\"verdict\":\"已完成\",\"reason\":\"r\",\"landed\":false},{\"code\":\"B\",\"verdict\":\"已完成\",\"reason\":\"r\",\"landed\":true},{\"code\":\"C\",\"verdict\":\"开发中\",\"reason\":\"r\",\"landed\":true}]}")
        ok("解析 landed：只有已完成的才有", pj["A"]?.landed == false && pj["B"]?.landed == true && pj["C"]?.landed == nil)
        var mt = wi("US-9", "甲", "开发中", nil); mt.title = "导出报表"
        ok("搜索：标题和编号都能搜，不分大小写", mt.matches("报表") && mt.matches("us-9") && !mt.matches("登录"))
        ok("类型标签：缺陷和用户故事颜色不同", typeColors("缺陷").fg != typeColors("用户故事").fg && typeColors("任务").fg == typeColors("").fg)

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
        WorkItemJudge.testThreshold = 80
        var judgedCodes: [[String]] = []
        func fakeJudge(dropLast: Bool) -> ([[String: Any]]) async -> [String: WorkItemJudgement] {
            return { facts in
                judgedCodes.append(facts.map { ($0["code"] as? String) ?? "" })
                var o: [String: WorkItemJudgement] = [:]
                for (k, f) in (dropLast ? Array(facts.dropLast()) : facts).enumerated() {   // 可以故意少给最后一条
                    let st = (f["status"] as? String) ?? ""
                    let v = st.contains("提测") || st.contains("修复完成") ? "已完成" : st.contains("开发") ? "开发中" : "未开始"
                    var j = WorkItemJudgement(verdict: v, reason: "按状态\(st)判断")
                    if v == "已完成" { j.landed = true }
                    if v != "已完成" { j.score = k % 2 == 0 ? 86 : 55; j.summary = "结论\(k)"; j.needs = k % 2 == 0 ? [] : ["补一下验收标准"]; j.dims = [22, 20, 16, 14, 14]; j.basis = ["依据"] }
                    o[(f["code"] as? String) ?? ""] = j
                }
                return o
            }
        }
        s.fakeJudge = fakeJudge(dropLast: true)
        s.sync()
        ok("点同步后在跑", s.syncing)
        s.sync()   // 正在同步再点不重复跑
        _ = await s.waitIdle(60)
        ok("同步做完", !s.syncing && s.result != nil, s.error ?? "")
        ok("演示数据 5 条都在", s.items.count == 5, "\(s.items.count)")
        ok("要关注的排在前面（开发中在已完成前）", (s.items.firstIndex { $0.verdict == "开发中" } ?? 99) < (s.items.firstIndex { $0.verdict == "已完成" } ?? -1))
        ok("我处理 / 我提的都带上", s.items.contains { $0.mine && $0.created } && s.items.contains { !$0.mine && $0.created } && s.items.contains { $0.mine && !$0.created })
        ok("少给的那条标判断不了并写明原因", s.items.contains { $0.verdict == "判断不了" && $0.reason.contains("没给结论") } && (s.error?.contains("1 条没给结论") ?? false), s.error ?? "")
        ok("第一次同步：5 条都交给 AI，一个会话", judgedCodes.count == 1 && judgedCodes[0].count == 5 && s.result?.judgedNow == 5 && s.result?.sessions == 1)
        ok("没做完的有分、已完成的没分", s.items.filter { $0.verdict == "已完成" }.allSatisfy { $0.score == nil } && s.items.contains { $0.score == 86 } && s.items.contains { $0.score == 55 })
        ok("同一档里分高的在前", { let l = s.items.filter { $0.verdict == "开发中" && $0.score != nil }; return l.count < 2 || (l[0].score ?? 0) >= (l[1].score ?? 0) }())

        print("\n[只判断没判断过或有变化的]")
        s.fakeJudge = fakeJudge(dropLast: false)
        s.sync(); _ = await s.waitIdle(60)
        ok("第二次同步：只把上次没给结论的那 1 条交给 AI", judgedCodes.count == 2 && judgedCodes[1].count == 1 && s.result?.reused == 4, "\(judgedCodes)")
        s.sync(); _ = await s.waitIdle(60)
        ok("第三次同步：都没变化，不开 AI 会话", judgedCodes.count == 2 && s.result?.judgedNow == 0 && s.result?.sessions == 0 && s.items.count == 5, "\(judgedCodes)")
        let keepScore = s.items.first { $0.score != nil }
        ok("沿用的那几条分数、结论都还在", keepScore?.summary?.hasPrefix("结论") == true && keepScore?.dims?.count == 5)

        print("\n[阈值和一键执行]")
        let ready = s.items.filter { $0.ready(80) }, lack = s.items.filter { $0.lacking(80) }
        ok("阈值 80：86 分的可一键执行、55 分的要补信息", !ready.isEmpty && ready.allSatisfy { ($0.score ?? 0) >= 80 } && !lack.isEmpty && lack.allSatisfy { ($0.score ?? 99) < 80 })
        let rr = await Hub.handle("issue", "list", ["ready": true])
        ok("issue list --ready 只列能一键执行的，带阈值", (((rr["result"] as? [String: Any])?["items"] as? [Any])?.count ?? -1) == ready.count && ((rr["result"] as? [String: Any])?["threshold"] as? Int) == 80, "\(rr)")
        WorkItemJudge.testThreshold = 50
        ok("阈值改成 50：55 分的也能一键执行（马上生效，不用重同步）", s.items.filter { $0.ready(s.threshold) }.count == ready.count + lack.count)
        WorkItemJudge.testThreshold = 80
        var launched: [String] = []
        s.fakeLaunch = { c in
            launched.append(c)
            if c.hasPrefix("progress:") { return ["ok": true, "progress": "第 2/7 阶段「设计」进行中"] }
            return c == lack.first?.code ? ["error": "不该发起"] : ["ok": true, "task": "T1000001", "progress": "第 1/7 阶段「需求」进行中"]
        }
        if let l = lack.first { s.launch(l.code) }
        ok("没达到阈值的点了也不发起", launched.isEmpty && s.item(lack.first?.code ?? "")?.launch == nil)
        if let r = ready.first {
            s.launch(r.code)
            ok("达到阈值：马上显示发起中", s.item(r.code)?.launch?.state == "发起中")
            s.launch(r.code)   // 发起中再点不重复
            _ = await Hub.wait(10) { s.item(r.code)?.launch?.state != "发起中" }
            let l = s.item(r.code)?.launch
            ok("发起成功：显示任务编号和进度，只发起一次", l?.state == "已发起" && l?.task == "T1000001" && (l?.progress.contains("需求") ?? false) && launched == [r.code], "\(String(describing: l)) \(launched)")
            s.refreshLaunch(r.code)
            _ = await Hub.wait(10) { (s.item(r.code)?.launch?.progress ?? "").contains("设计") }
            ok("查进度：更新到最新阶段", s.item(r.code)?.launch?.progress.contains("设计") ?? false)
            s.sync(); _ = await s.waitIdle(60)
            ok("重新同步后一键执行的情况还在", s.item(r.code)?.launch?.task == "T1000001")
            ok("重开还在", WorkItemStore().item(r.code)?.launch?.state == "已发起")
        }
        if let r2 = ready.dropFirst().first {
            s.fakeLaunch = { _ in ["error": "多台电脑在线，要指定用哪台的 Build"] }
            s.launch(r2.code)
            _ = await Hub.wait(10) { s.item(r2.code)?.launch?.state != "发起中" }
            ok("发起失败：写原因", s.item(r2.code)?.launch?.state == "失败" && (s.item(r2.code)?.launch?.error.contains("多台电脑") ?? false))
        }
        s.fakeLaunch = nil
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
        ok("没变化的照样沿用（AI 一条都不用判断）", s.items.count == 5 && s.error == nil && s.result?.judgedNow == 0, s.error ?? "")
        for i in s.items.indices { s.debugForget(i) }
        s.sync(); _ = await s.waitIdle(30)
        ok("AI 一条都没给：Linky 照样更新，页签说 bot 没判断成", s.items.count == 5 && s.items.allSatisfy { $0.verdict == "判断不了" } && s.error != nil, s.error ?? "")
        s.fakeJudge = nil
        WorkItemJudge.testThreshold = nil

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
        let t = s.threshold
        print("[workitems] 这次交给 AI \(r.judgedNow ?? 0) 条，沿用上次 \(r.reused ?? 0) 条，开了 \(r.sessions ?? 0) 个 AI 会话，判断用了 \(r.seconds ?? 0) 秒")
        print("[workitems] 打了分 \(r.items.filter { $0.score != nil }.count) 条（没做完的 \(r.items.filter { $0.verdict != "已完成" }.count) 条），阈值 \(t)：可一键执行 \(r.items.filter { $0.ready(t) }.count)，要补信息 \(r.items.filter { $0.lacking(t) }.count)")
        let scores = r.items.compactMap(\.score).sorted()
        if !scores.isEmpty { print("[workitems] 分数：最低 \(scores.first!)，中位 \(scores[scores.count / 2])，最高 \(scores.last!)") }
        print("[workitems] 没做完但没打分的：\(r.items.filter { $0.verdict != "已完成" && $0.score == nil }.count)；没写一句话结论的：\(r.items.filter { $0.score != nil && ($0.summary ?? "").isEmpty }.count)")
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

    /// 演示：改成 20 天前更新过，自动归档
    static func old(_ w: WorkItem) -> WorkItem { var x = w; x.updatedAt = WorkItemJudge.dayFmt.string(from: Date().addingTimeInterval(-20 * 86400)); return x }

    /// 客户端页在屏幕外渲染成图（深色、浅色各看过一种就行，这里用深色）
    static func clientShot<V: View>(_ dir: String, _ name: String, _ v: V, then: @escaping () -> Void) {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 760, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: v.padding(.top, 16).frame(width: 760, height: 620, alignment: .topLeading).background(Color(nsColor: .windowBackgroundColor)))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                print("[workitems] 截图 \(name)")
            }
            win.orderOut(nil); then()
        }
    }

    static func demo() -> WorkItemsResult {
        func it(_ code: String, _ title: String, _ type: String, _ st: String, _ mine: Bool, _ created: Bool, _ v: String, _ why: String,
                _ score: Int? = nil, _ sum: String? = nil, _ dims: [Int]? = nil, needs: [String]? = nil, basis: [String]? = nil, ws: String = "示例应用组") -> WorkItem {
            let raw = ["用户故事": "user_story", "缺陷": "bug", "需求": "requirement", "任务": "task"][type] ?? ""
            var w = WorkItem(id: code, code: code, title: title, type: raw, typeName: type, workspace: ws, status: st, statusCategory: "", mine: mine, created: created,
                             url: "https://linky.example.com/ui/issues/" + code, verdict: v, reason: why)
            w.score = score; w.summary = sum; w.dims = dims; w.needs = needs; w.basis = basis; w.fp = "demo"
            w.updatedAt = WorkItemJudge.dayFmt.string(from: Date().addingTimeInterval(-86400))
            if v == "已完成" { w.landed = true }
            return w
        }
        var launched = it("US-2026-000105", "设置页加深色模式开关", "用户故事", "计划", true, true, "未开始", "还是计划，没有流转和 Build 任务",
                          88, "目标和改动位置都清楚，可以直接交给 AI 做", [23, 22, 18, 13, 12], basis: ["描述写明了开关位置和默认值", "已有浅色主题的切换做法可沿用"])
        launched.launch = WorkItemLaunch(at: Date(), state: "已发起", task: "T1000123", progress: "第 2/7 阶段「设计」进行中")
        return WorkItemsResult(syncedAt: Date().addingTimeInterval(-3600), items: [
            it("US-2026-000102", "登录页加记住账号", "用户故事", "开发进行中", true, false, "开发中", "12-12 进入开发，Build 任务正在执行",
               84, "范围小、验收清楚，AI 能直接做完", [22, 21, 17, 12, 12], basis: ["描述写清了记住哪些信息", "登录页已有同类开关可参考", "勾选和不勾选两种情况都能测"]),
            it("RQ-2026-000301", "首页加待办卡片", "需求", "开发中", true, true, "开发中", "关联的故事已提测，另一条还在开发",
               62, "卡片要显示哪些待办没说清，先补范围", [14, 18, 12, 9, 9], needs: ["写明卡片里列哪几类待办、最多几条", "补一张卡片样式的草图或参考页面"], basis: ["只写了「加待办卡片」", "首页已有卡片布局可复用"], ws: "示例平台组"),
            launched,
            it("US-2026-000104", "批量导入支持 Excel 模板", "用户故事", "计划", true, true, "未开始", "还是计划，没有任何开发迹象",
               91, "模板列和校验规则都写了，可以直接做", [24, 23, 18, 13, 13], basis: ["描述附了模板列说明", "已有 CSV 导入可沿用", "校验失败的提示写明了"]),
            it("BG-2026-000201", "保存时偶发提示网络错误", "缺陷", "待处理", false, true, "未开始", "还是待处理，没有流转、评论和 Build 任务",
               38, "复现条件不清楚，AI 没法确定改哪", [10, 8, 9, 6, 5], needs: ["写下复现步骤和出现的时间点", "附一份出错时的日志或截图", "说明是所有人都会还是个别账号"], basis: ["只有一句现象描述", "没有日志和复现步骤"], ws: "示例平台组"),
            it("BG-2026-000203", "导入模板下载后打不开", "缺陷", "已转故事", true, false, "判断不了", "已转成故事，看不出转过去的那条做到哪了",
               45, "已转成故事，要看转过去的那条再定", [12, 12, 8, 7, 6], needs: ["在评论里写一下转成了哪条故事"], basis: ["状态是已转故事", "没有关联的故事编号"]),
            it("US-2026-000101", "导出报表支持按月份筛选", "用户故事", "提测完成", true, true, "已完成", "12-10 流转到提测完成，评论写了已合入"),
            it("BG-2026-000202", "列表滚动到底不再加载", "缺陷", "修复完成", true, false, "已完成", "评论写了已修复并推送到测试分支", ws: "示例平台组"),
            old(it("US-2026-000099", "导出报表加合计行", "用户故事", "提测完成", true, true, "已完成", "11-28 提测完成，评论写了已合入")),
            old(it("BG-2026-000190", "导出文件名乱码", "缺陷", "修复完成", true, false, "已完成", "评论写了已修复并推送", ws: "示例平台组")),
        ], total: 11, excluded: ["发布完成": 2, "已失效": 1], notes: ["没查代码：进度和信心分只按 Linky 里的记录判断"], backend: "Kiro",
           judgedNow: 3, reused: 5, sessions: 1, seconds: 48)
    }

    static func snaps(_ dir: String, done: @escaping () -> Void) {
        let s = WorkItemStore.shared
        WorkItemJudge.testThreshold = 80
        s.setDemo(nil)
        shot(dir, "workitems-empty.png") {
            s.setDemo(demo(), syncing: true, phase: "工作项 bot 在判断进度、打信心分（3 条，0/1 批，用 Kiro）")
            shot(dir, "workitems-syncing.png") {
                s.setDemo(demo())
                shot(dir, "workitems-done.png") {
                    s.demoOpen = "US-2026-000104"
                    shot(dir, "workitems-ready.png") {
                        s.demoOpen = "RQ-2026-000301"; s.demoFilter = .lacking
                        shot(dir, "workitems-lacking.png") {
                            s.demoOpen = "US-2026-000105"; s.demoFilter = .ready
                            shot(dir, "workitems-launched.png") {
                                s.demoOpen = nil; s.demoFilter = nil
                                s.setDemo(demo(), error: "同步失败：Linky 没登录或登录过期：在终端跑一次 linky login 再同步")
                                shot(dir, "workitems-error.png") {
                                    s.setDemo(demo())
                                    UserDefaults.standard.set("示例应用组", forKey: "workItemFolded")
                                    shot(dir, "workitems-folded.png") {
                                        UserDefaults.standard.removeObject(forKey: "workItemFolded")
                                        s.demoWorkspace = "示例平台组"
                                        shot(dir, "workitems-workspace.png") {
                                            s.demoWorkspace = nil; s.demoQuery = "导出"
                                            shot(dir, "workitems-search.png") {
                                                s.demoQuery = nil
                                                clientShot(dir, "client-workitems.png", WorkItemsClientView()) {
                                                    clientShot(dir, "client-archived.png", WorkItemsClientView(archived: true)) {
                                                        clientShot(dir, "client-search.png", WorkItemsClientView(query: "导出")) { done() }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
