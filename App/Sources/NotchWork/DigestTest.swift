import AppKit
import SwiftUI

/// 调试用：NOTCH_DIGEST_TEST=fake|real 时不弹窗，在临时数据目录里造数据把「每晚整合」整套走一遍。
/// 必须设 NOTCH_HOME（路径里要有 nw131-test），绝不碰真实数据。
/// fake：用脚本假装 AI，检查收起、合并、无变化跳过、撤销、解析失败的兜底；NOTCH_SNAP_OUT=目录 时顺便渲染截图。
/// real：真调一次 kiro-cli，只看能不能解析、不改坏东西。
@MainActor
enum DigestTest {
    static func run(_ mode: String, done: @escaping () -> Void) {
        guard Paths.home.contains("nw131-test") else {
            print("[digest-test] 拒绝运行：数据目录必须在 nw131-test 临时目录里"); done(); return
        }
        Task { @MainActor in
            if mode == "schedule" { await schedule() } else if mode == "real" { await real() } else if mode == "check" { await DigestCheck.run() } else { await fake() }
            done()
        }
    }

    static var fails = 0
    static func check(_ ok: Bool, _ what: String) {
        print((ok ? "[PASS] " : "[FAIL] ") + what); fflush(stdout)
        if !ok { fails += 1 }
    }
    static func conv(_ id: String) -> Conv? { Store.shared.data.conversations.first { $0.id == id } }

    /// 假 AI：从提示词里按标题找代号，照约定格式回答（前后故意带废话和围栏，测解析）
    static var calls = 0
    static let scripted: DigestAI = { prompt in
        calls += 1
        func alias(_ prefix: String, _ needle: String) -> String? {
            for l in prompt.components(separatedBy: "\n") where l.hasPrefix(prefix) && l.contains(needle) { return String(l.prefix { $0 != " " }) }
            return nil
        }
        guard let a = alias("C", "标题:导出功能第一版"), let b = alias("C", "标题:导出功能补上 Excel") else {
            return .success("我没找到要整合的东西")
        }
        let json = """
        好的，整合结果如下：
        ```json
        {"lines":[{"key":"导出功能","title":"NW-9 导出功能","status":"CSV 和 Excel 都做完了","convs":["\(a)","\(b)"]}],
         "collapse":[{"conv":"\(a)","by":"\(b)","reason":"导出功能在后一个对话里已做完"}],
         "summary":"导出功能的两个对话合成了一条，旧对话已收起；还有一个 5 天的等我对话没处理。"}
        ```
        """
        return .success(json)
    }

    static func schedule() async {
        let file = URL(fileURLWithPath: Paths.home).appendingPathComponent("daily-tasks.json")
        let tasks = DailyTasks.shared
        let morning = clockFmt.date(from: "2026-12-21 09:00")!
        let due = clockFmt.date(from: "2026-12-21 14:35")!
        tasks.setTime(14 * 60 + 35, now: morning)
        check(tasks.next == due && DailyTasks(file: file).timeLabel == "14:35", "修改时间并持久化到分钟")
        var events: [String] = []
        func run(_ date: Date, manual: Bool = false) async {
            await tasks.execute(manual: manual, now: date, code: {
                events.append("code")
                await tasks.execute(manual: false, now: date, code: { events.append("duplicate"); return "" }, digest: { "" })
                await Task.yield()
                events.append("failed")
                return "代码日报失败"
            }, digest: { events.append("digest"); return "小结完成" })
        }
        await run(due.addingTimeInterval(-1))
        check(events.isEmpty, "未到时间不执行")
        await run(due)
        await run(due.addingTimeInterval(30))
        check(events == ["code", "failed", "digest"], "按序执行、失败继续、重复唤醒不重入")
        check(DailyTasks(file: file).plan.lastSlot == "2026-12-21", "重启保留完成日期")
        await run(due.addingTimeInterval(3 * 86400 + 300))
        check(events.count == 6 && tasks.plan.lastSlot == "2026-12-24", "错过多天只补最近一轮")
        await run(due, manual: true)
        check(events.count == 9 && tasks.plan.lastSlot == "2026-12-24", "手动运行不消耗自动计划")
        tasks.setTime(0, now: morning)
        check(clockFmt.string(from: tasks.next!) == "2026-12-22 00:00", "时间调到过去，从下一个时间点开始")
        tasks.setTime(23 * 60, now: Date())
        if let dir = ProcessInfo.processInfo.environment["NOTCH_SNAP_OUT"] {
            let form = Form { Section("定时任务") { DailyTaskSettings() } }.formStyle(.grouped)
            await DigestCheck.shot(form, 730, 320, dir + "/daily.png")
        }
        print("[schedule] 失败 \(fails) 项")
        fflush(stdout)
    }

    static func fake() async {
        let eng = DigestEngine.shared
        eng.verbose = true
        let store = Store.shared
        let A = "Kiro::A", B = "Kiro::B"
        store.reload(force: true)
        print("[digest-test] 一、第一次整合（假 AI）")
        let r1 = await eng.run(manual: true, ai: scripted)
        guard case .done(let rec) = r1 else { check(false, "第一次应整合成功，实际：\(r1)"); return }
        check(calls == 1, "AI 被调用 1 次")
        check(conv(A)?.status == "done" && conv(A)?.foldedBy == B, "A 对话（三天前开）被收起，记下被 B 取代")
        check(conv(B)?.status == "open", "B 对话保持进行中")
        check(rec.collapsed.count == 1 && rec.collapsed[0].reason.contains("做完"), "小结里记了收起原因：\(rec.collapsed.first?.reason ?? "")")
        check(rec.summary.hasPrefix(DigestEngine.statsLine(rec)) && rec.summary.hasPrefix("本次实际：收起 1 个重复对话。"), "小结开头是应用写的实际数字：\(rec.summary)")
        check(!rec.summary.contains("合成了一条") && rec.summary.contains("5 天的等我对话"), "AI 正文里带数字的那句去掉了，其余保留")
        let today = dayFmt.string(from: Date())
        check(eng.latest?.file == "\(today).json" && FileManager.default.fileExists(atPath: DigestEngine.dir + "/\(today).json"), "小结已存成 digest/\(today).json")
        if let out = ProcessInfo.processInfo.environment["NOTCH_SNAP_OUT"] { await snaps(out) }

        print("[digest-test] 二、没变化，第二次应跳过")
        let r2 = await eng.run(manual: false, ai: scripted)
        if case .skipped(let s) = r2 { check(s.contains("无变化，跳过"), "跳过：\(s)") } else { check(false, "第二次应跳过：\(r2)") }
        check(calls == 1, "第二次没有调 AI（累计 \(calls) 次）")
        let logText = (try? String(contentsOfFile: DigestEngine.dir + "/log.txt", encoding: .utf8)) ?? ""
        check(logText.contains("无变化，跳过"), "日志里有「无变化，跳过」")

        print("[digest-test] 三、撤销")
        eng.undoCollapse(A)
        check(conv(A)?.status == "open" && conv(A)?.foldedBy == nil && conv(A)?.doneAt == nil, "撤销收起：A 恢复成进行中")
        let r2b = await eng.run(manual: false, ai: scripted)
        if case .skipped = r2b { check(calls == 1, "撤销是自己的改动，下次不算变化，不调 AI") } else { check(false, "撤销后应跳过：\(r2b)") }

        store.mutate { $0.conversations[0].updatedAt = "2026-01-01T00:00:00Z" }
        let r3 = await eng.run(manual: true, ai: scripted)
        guard case .done = r3 else { check(false, "再次整理失败"); return }
        check(calls == 2, "有变化才再调 AI（累计 \(calls) 次）")
        check(conv(A)?.status == "open", "A 被用户撤销过，不再自动收起")
        print("[digest-test] 五、解析失败兜底")
        store.mutate { $0.conversations[0].updatedAt = nowString() }
        let dataBefore = try? Data(contentsOf: URL(fileURLWithPath: Paths.data))
        let r4 = await eng.run(manual: true, ai: { _ in .success("对不起，我没法按格式回答。") })
        if case .failed(let m) = r4 { check(true, "AI 回答不是 JSON → 失败：\(m)") } else { check(false, "应失败：\(r4)") }
        check((try? Data(contentsOf: URL(fileURLWithPath: Paths.data))) == dataBefore, "失败时对话数据没动")
        let r5 = await eng.run(manual: true, ai: { _ in .success(#"{"summary":"x","collapse":[{"conv":"C99","by":"C98"}]}"#) })
        if case .done(let rc) = r5 { check(rc.collapsed.isEmpty, "AI 乱给代号：不收起") } else { check(false, "乱代号应当安全地整理完") }
        store.mutate { $0.conversations[0].updatedAt = "2026-02-01T00:00:00Z" }
        let r6 = await eng.run(manual: true, ai: { _ in .failure(AIError(msg: "超时")) })
        if case .failed = r6 { check(true, "AI 没跑成 → 失败，什么都没改") } else { check(false, "应失败") }
        let log2 = (try? String(contentsOfFile: DigestEngine.dir + "/log.txt", encoding: .utf8)) ?? ""
        check(log2.contains("整合失败"), "日志里记了失败")

        print("[digest-test] 六、新收起规则：不看谁先开")
        let hourAgo = { (h: Double) -> String in
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; f.timeZone = .current
            return f.string(from: Date().addingTimeInterval(-h * 3600))
        }
        func mk(_ id: String, _ title: String, created: Double, updated: Double, status: String, stage: String?) -> Conv {
            Conv(id: id, tool: "Kiro", session: id, work: "测试", title: title, next: nil, who: "me", size: "small", status: status,
                 createdAt: hourAgo(created), updatedAt: hourAgo(updated), doneAt: status == "done" ? hourAgo(updated) : nil,
                 stage: stage, item: "NW-77 " + title)
        }
        store.mutate { d in
            d.conversations.append(mk("Kiro::E", "早开早完成的需求", created: 72, updated: 48, status: "done", stage: nil))
            d.conversations.append(mk("Kiro::F", "晚开还挂着的需求", created: 24, updated: 24, status: "open", stage: "dev"))
            d.conversations.append(mk("Kiro::G", "都开着最近刚动的", created: 48, updated: 1, status: "open", stage: "dev"))
            d.conversations.append(mk("Kiro::H", "都开着很久没动的", created: 24, updated: 30, status: "open", stage: "dev"))
            d.conversations.append(mk("Kiro::I", "同时动的甲", created: 10, updated: 5, status: "open", stage: "dev"))
            d.conversations.append(mk("Kiro::J", "同时动的乙", created: 9, updated: 5, status: "open", stage: "dev"))
        }
        let r7 = await eng.run(manual: true, ai: { prompt in
            func al(_ needle: String) -> String { prompt.components(separatedBy: "\n").first { $0.hasPrefix("C") && $0.contains("标题:" + needle) }.map { String($0.prefix { $0 != " " }) } ?? "C0" }
            let j = """
            {"lines":[],"collapse":[
              {"conv":"\(al("晚开还挂着的需求"))","by":"\(al("早开早完成的需求"))","reason":"同一需求早开的那个已结束"},
              {"conv":"\(al("都开着最近刚动的"))","by":"\(al("都开着很久没动的"))","reason":"重复"},
              {"conv":"\(al("同时动的甲"))","by":"\(al("同时动的乙"))","reason":"重复"}],
             "summary":"重复的对话收起了 5 个。还剩一件等你拍板。"}
            """
            return .success(j)
        })
        guard case .done(let rec7) = r7 else { check(false, "第六段应整合成功：\(r7)"); return }
        check(conv("Kiro::F")?.status == "done" && conv("Kiro::F")?.foldedBy == "Kiro::E", "早开早完成 + 晚开挂着 → 收起晚开的那个")
        check(conv("Kiro::E")?.status == "done" && conv("Kiro::E")?.foldedBy == nil, "早开已完成的那个不动")
        check(conv("Kiro::H")?.status == "done" && conv("Kiro::H")?.foldedBy == "Kiro::G" && conv("Kiro::G")?.status == "open", "两个都开着 → 收起最近没动的（AI 方向给反了也照规则收）")
        check(conv("Kiro::I")?.status == "open" && conv("Kiro::J")?.status == "open", "两个都开着、同时动的 → 不收")
        let log7 = (try? String(contentsOfFile: DigestEngine.dir + "/log.txt", encoding: .utf8)) ?? ""
        check(log7.contains("分不出该收哪个"), "不收的那对在日志里写了原因")
        check(rec7.collapsed.count == 2, "实际收起 2 个（\(rec7.collapsed.count)）")
        let f7 = rec7.collapsed.first { $0.conv == "Kiro::F" }, h7 = rec7.collapsed.first { $0.conv == "Kiro::H" }
        check(f7.map(DigestEngine.collapseText) == "「晚开还挂着的需求」已在「早开早完成的需求」里完成，已收起", "收起说明（完成）：\(f7.map(DigestEngine.collapseText) ?? "")")
        check(h7.map(DigestEngine.collapseText) == "「都开着很久没动的」已被「都开着最近刚动的」接着推进，已收起", "收起说明（接着推进）：\(h7.map(DigestEngine.collapseText) ?? "")")
        check(rec7.summary.hasPrefix("本次实际：收起 2 个重复对话。"), "小结数字和实际一致：\(rec7.summary)")
        check(!rec7.summary.contains("收起了 5 个") && rec7.summary.contains("还剩一件等你拍板"), "AI 写错的数字去掉了，其余正文保留")
        eng.undoCollapse("Kiro::H")
        check(conv("Kiro::H")?.status == "open" && conv("Kiro::H")?.foldedBy == nil, "新规则收起的也能撤销")
        print("[digest-test] 结果：\(fails == 0 ? "全部通过" : "有 \(fails) 项失败")")
    }

    // MARK: 真调一次 kiro-cli
    static func real() async {
        let eng = DigestEngine.shared
        eng.verbose = true
        Store.shared.reload(force: true)
        let t0 = Date()
        let r = await eng.run(manual: true)   // 默认就是真的 kiro-cli
        print("[digest-test] 真 AI 用时 \(Int(Date().timeIntervalSince(t0))) 秒")
        switch r {
        case .done(let rec):
            print("[digest-test] 解析成功：收起 \(rec.collapsed.count) 个对话。\(rec.summary)")
        case .skipped(let s): print("[digest-test] 跳过：\(s)")
        case .failed(let m): print("[digest-test] 失败（兜底，什么都没改）：\(m)")
        }
    }

    // MARK: 截图
    static func snaps(_ dir: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func shot(_ v: some View, _ w: CGFloat, _ h: CGFloat, _ name: String) async {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: v.frame(width: w, height: h).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            try? await Task.sleep(nanoseconds: 900_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name))
            }
            win.orderOut(nil)
        }
        Store.shared.tick = Date()
        let m0 = NotchModel(); m0.tab = 0
        await shot(NotchExpanded(model: m0, store: Store.shared), 690, 720, "1-对话页签-时长标记.png")
        let m2 = NotchModel(); m2.tab = 0; m2.detail = "digest"
        await shot(NotchExpanded(model: m2, store: Store.shared), 690, 900, "3-今晚小结弹窗.png")
        // 小龙头上的提示
        let v = DragonView(offscreen: true)
        let s = Store.shared
        let waiting = s.open.filter { $0.waitingMe }.count
        let overdue = s.open.filter { s.hangMinutes($0) > 4320 }.count
        v.setCaption("\(waiting) 个在等你" + (overdue > 0 ? " · \(overdue) 件超过 3 天" : ""), alert: true)
        v.preview(.alert, hover: false, look: .zero); v.pose(at: 0.45); v.showChrome(true)
        if let im = v.image(scale: 2, background: DragonArt.c(0x1E1E26)) { DragonIcon.png(im, to: dir + "/4-小龙头上的提示.png") }
        print("[digest-test] 提示文字：\(waiting) 个在等你 · \(overdue) 件超过 3 天")
    }
}
