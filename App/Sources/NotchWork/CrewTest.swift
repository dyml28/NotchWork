import AppKit
import SwiftUI

/// 测试用（必须配合 NOTCH_HOME 指到测试目录）：
///   NOTCH_CREW_TEST=route    只读：拿 Kiro Crew 会话表里最近几条，看对话跟进会走哪条路
///   NOTCH_CREW_TEST=live     真跑：用「回复 OK」新开一个 Kiro Crew 会话，再在同一会话里接着说一轮，
///                            再按对话跟进的回复路径（认出会话位置 → 接着说）走一轮；打印会话位置，测完由调用方关掉
///   NOTCH_CREW_TEST=again:会话位置 按对话跟进的回复路径接着一个指定会话说一句（会话关掉了也要接上）
///   NOTCH_CREW_TEST=asked    关掉自动批准新开会话，看遇到审批时的结果（本机 Kiro Crew 审批是 auto 时多半直接做完）
///   NOTCH_CREW_TEST=snap:目录 屏幕外渲染「在 Kiro Crew 开会话」页和对话卡片里的 Kiro Crew 状态
@MainActor
enum CrewTest {
    static func line(_ s: String) { print("[crew] " + s); fflush(stdout) }

    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        if mode == "route" { route(); done(0); return }
        if mode == "live" { Task { done(await live()) }; return }
        if mode.hasPrefix("again:") { Task { done(await again(String(mode.dropFirst(6)))) }; return }
        if mode == "asked" { Task { done(await asked()) }; return }
        if mode.hasPrefix("rename:") { let sl = String(mode.dropFirst(7)); Task { let e = await CrewCLI.bg { CrewCLI.rename(sl, CrewCLI.title(forTask: "【桌宠测试】请只回复 OK")) }; line("改名：" + (e ?? "成功")); done(e == nil ? 0 : 1) }; return }
        if mode.hasPrefix("keep:") { Task { done(await keep(String(mode.dropFirst(5)))) }; return }
        if mode.hasPrefix("cards:") { cards(String(mode.dropFirst(6))) { done(0) }; return }
        if mode.hasPrefix("real:") { Task { done(await real(String(mode.dropFirst(5)))) }; return }
        if mode.hasPrefix("snap:") { snap(String(mode.dropFirst(5))) { done(0) }; return }
        line("不认识的模式 \(mode)"); done(2)
    }

    static func route() {
        line("kirocrew = \(CrewCLI.exe() ?? "没找到")")
        let m = CrewCLI.sessionMap()
        let open = CrewCLI.openSlots()
        line("会话表 \(m.count) 条，界面里开着 \(open.count) 个")
        let keys = m.keys.sorted().suffix(4)
        for k in keys {
            let sid = (m[k]?["sid"] as? String) ?? ""
            let c = Conv(id: "t", tool: "Kiro", session: sid, work: "测试", title: "t", next: nil, who: "me", size: "small", status: "open")
            let slot = String(k.dropFirst("dashboard:".count))
            line("\(k) 开着=\(open.contains(slot)) → \(ConvReplyRouter.route(for: c))")
        }
        let crewTool = Conv(id: "t2", tool: "Kiro Crew", session: "sess_nope", work: "测试", title: "某个子会话", next: "看结果", who: "me", size: "small", status: "open")
        line("对不上的 Kiro Crew 对话 → \(ConvReplyRouter.route(for: crewTool))")
        line("前情摘要示例：" + CrewCLI.contextSummary(slot: nil, title: "某个子会话", next: "看结果").replacingOccurrences(of: "\n", with: " ⏎ "))
        let sample = #"{"status": "asked", "asks": 1, "ask_events": [{"kind": "approval", "slot": "chat-1-1", "text": "run_command", "t_s": "3.0"}], "slot": "chat-1-1", "run_id": "abc", "error": "", "exit_code": 3}"#
        let o = CrewCLI.parse(Data(("headless: poll=1\n" + sample).utf8), code: 3)
        line("解析要批准的结果：状态=\(o.status) 退出码=\(o.code) 会话=\(o.slot) 要处理=\(o.asks)")
        line("没起 Kiro Crew 时的提示：" + CrewCLI.friendly(CrewOut(status: "no_gateway", code: 8), stderr: ""))
        let rows = [CrewCLI.Row(role: "user", content: "[headless run cli:abc]\n\nhi"), CrewCLI.Row(role: "tool", content: "Tool: Read the file"), CrewCLI.Row(role: "assistant", content: "OK")]
        line("取回答：\(CrewCLI.answer(in: rows, runId: "abc"))；过程：\(CrewCLI.progress(Array(rows.prefix(2))))")
        let saved = CrewCLI.exeOverride
        CrewCLI.exeOverride = "/nonexistent/kirocrew"
        line("没装时 → \(ConvReplyRouter.route(for: crewTool))")
        CrewCLI.exeOverride = saved
    }

    static func waitRun(_ id: String) async -> CrewRun? {
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let r = CrewStore.shared.runs.first(where: { $0.id == id }), !r.running { return r }
            if let r = CrewStore.shared.runs.first(where: { $0.id == id }), !r.progress.isEmpty { line("过程：" + r.progress) }
        }
        return nil
    }

    static func live() async -> Int32 {
        let dir = NSTemporaryDirectory() + "nw-crew-live"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let cs = CrewStore.shared
        if let e = cs.start(task: "这是桌宠的接入测试，请只回复 OK 两个字母，不要做别的，也不要运行任何命令。", cwd: dir) { line("开不了：" + e); return 1 }
        guard let id = cs.runs.first?.id, let r1 = await waitRun(id) else { line("第一轮没等到结果"); return 1 }
        line("第一轮：状态=\(r1.last?.phase ?? "?") 会话=\(r1.slot) 回答=\(r1.last?.answer ?? "") 错误=\(r1.last?.error ?? "")")
        guard r1.last?.phase == "done", !r1.slot.isEmpty else { return 1 }
        cs.reply(id, "再测一次，请只回复 OK2，不要做别的。")
        guard let r2 = await waitRun(id) else { line("第二轮没等到结果"); return 1 }
        line("第二轮（桌宠会话里接着说）：状态=\(r2.last?.phase ?? "?") 会话=\(r2.slot) 回答=\(r2.last?.answer ?? "")")
        // 对话跟进的回复路径：用会话表里的对话编号认出这个会话
        let sid = (CrewCLI.sessionMap()["dashboard:" + r2.slot]?["sid"] as? String) ?? ""
        let conv = Conv(id: "crew-live", tool: "Kiro", session: sid, work: "测试", title: "接入测试", next: nil, who: "me", size: "small", status: "open")
        let rs = ReplyStore.shared
        await rs.refresh(conv)
        line("对话编号 \(sid) → \(String(describing: rs.info[conv.id]?.route))")
        guard let route = rs.info[conv.id]?.route, case .crew = route else { return 1 }
        rs.send(conv, route: route, text: "第三次，请只回复 OK3。")
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let st = rs.state(conv.id), st.phase != .running { break }
        }
        let st = rs.state(conv.id)
        line("第三轮（对话跟进里回复）：状态=\(st?.phase.rawValue ?? "?") 回答=\(st?.answer ?? "") 错误=\(st?.error ?? "")")
        line("测试会话位置：\(r2.slot)")
        return st?.phase == .done ? 0 : 1
    }

    /// 对话跟进的回复路径接着一个指定会话说一句（会话在界面里关掉了也要能接上）
    static func again(_ slot: String) async -> Int32 {
        line("发之前界面里开着=\(CrewCLI.openSlots().contains(slot))")
        let sid = (CrewCLI.sessionMap()["dashboard:" + slot]?["sid"] as? String) ?? ""
        let conv = Conv(id: "crew-again", tool: "Kiro", session: sid, work: "测试", title: "接入测试", next: nil, who: "me", size: "small", status: "open")
        let rs = ReplyStore.shared
        await rs.refresh(conv)
        guard let route = rs.info[conv.id]?.route, case .crew = route else { line("没认出会话：\(String(describing: rs.info[conv.id]?.route))"); return 1 }
        rs.send(conv, route: route, text: "请只回复 OK4。")
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let st = rs.state(conv.id), st.phase != .running { break }
        }
        let st = rs.state(conv.id)
        line("结果：状态=\(st?.phase.rawValue ?? "?") 回答=\(st?.answer ?? "") 错误=\(st?.error ?? "")；之后界面里开着=\(CrewCLI.openSlots().contains(slot))")
        return st?.phase == .done ? 0 : 1
    }

    /// 关掉自动批准时，遇到工具审批应停下并提示去 Kiro Crew 批准
    static func asked() async -> Int32 {
        UserDefaults.standard.set(false, forKey: CrewStore.trustKey)
        defer { UserDefaults.standard.removeObject(forKey: CrewStore.trustKey) }
        let dir = NSTemporaryDirectory() + "nw-crew-live"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let cs = CrewStore.shared
        if let e = cs.start(task: "这是桌宠的审批测试：请用命令行工具运行 curl -s -o /dev/null -w %{http_code} https://example.com 并把输出告诉我；如果不能运行就直接说不能。", cwd: dir) { line("开不了：" + e); return 1 }
        guard let id = cs.runs.first?.id, let r = await waitRun(id) else { line("没等到结果"); return 1 }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        line("状态=\(r.last?.phase ?? "?") 要处理=\(r.last?.asks ?? []) 回答=\(r.last?.answer.prefix(80) ?? "") 错误=\(r.last?.error ?? "") 会话=\(r.slot) 之后界面里开着=\(CrewCLI.openSlots().contains(r.slot))")
        return 0
    }

    /// 真跑并截图（屏幕外渲染真实界面，不动主人的屏幕）：NOTCH_CREW_TEST=real:截图目录，
    /// 还要 NOTCH_CREW_SID=要回复的 Kiro Crew 对话编号、NOTCH_CREW_DIR=新开会话用的目录
    static func real(_ dir: String) async -> Int32 {
        let env = ProcessInfo.processInfo.environment
        guard let sid = env["NOTCH_CREW_SID"], let cwd = env["NOTCH_CREW_DIR"] else { line("缺 NOTCH_CREW_SID / NOTCH_CREW_DIR"); return 2 }
        UserDefaults.standard.set(false, forKey: "topicMode")
        UserDefaults.standard.set(cwd, forKey: "crewLastDir")
        UserDefaults.standard.removeObject(forKey: CrewStore.trustKey)
        let conv = Conv(id: "Kiro::" + sid, tool: "Kiro", session: sid, work: "个人工作台桌宠App", title: "【测试】Kiro Crew 回复测试", next: "在桌宠里回复测试", who: "me", size: "small", status: "open", updatedAt: nowString())
        Store.shared.mutate { $0.conversations = [conv]; $0.works = [Work(name: "个人工作台桌宠App", createdAt: nowString())] }
        let bg = Color(red: 0.07, green: 0.06, blue: 0.10)
        func popup(_ m: NotchModel, _ name: String, h: CGFloat = 760) async {
            await shotAsync(AnyView(NotchExpanded(model: m, store: Store.shared).background(bg).environment(\.colorScheme, .dark)), 460, h, (dir as NSString).appendingPathComponent(name))
        }
        func waitUntil(_ secs: Int, _ cond: () -> Bool) async -> Bool {
            for _ in 0..<(secs * 2) { if cond() { return true }; try? await Task.sleep(nanoseconds: 500_000_000) }
            return cond()
        }
        // 1. 对话跟进里回复
        let rs = ReplyStore.shared
        let m1 = NotchModel(); m1.tab = 0; m1.expanded.insert(conv.id)
        await rs.refresh(conv)
        line("1 路由：\(String(describing: rs.info[conv.id]?.route))")
        guard let route = rs.info[conv.id]?.route, case .crew = route else { return 1 }
        rs.demoComposing = [conv.id]; rs.demoText = "回复 OK"
        await popup(m1, "1a-对话跟进-回复框.png")
        rs.demoComposing = []
        rs.send(conv, route: route, text: "回复 OK")
        _ = await waitUntil(20) { !(rs.state(conv.id)?.progress ?? "").isEmpty }
        await popup(m1, "1b-对话跟进-Kiro Crew 在跑.png")
        _ = await waitUntil(600) { rs.state(conv.id)?.phase != .running }
        let st = rs.state(conv.id)
        line("1 结果：\(st?.phase.rawValue ?? "?") 回答=\(st?.answer ?? "") 错误=\(st?.error ?? "")")
        await popup(m1, "1c-对话跟进-收到 Kiro Crew 回复.png")
        // 2. 新开会话 + 接着说
        let cs = CrewStore.shared
        cs.setDemo([])
        let m2 = NotchModel(); m2.tab = 0; m2.detail = "crew"
        await popup(m2, "2a-新开会话-填写前.png", h: 900)
        if let e = cs.start(task: "这是桌宠新开会话的测试：请只回复 OK，不要做别的，也不要运行任何命令或登记对话跟进。", cwd: cwd) { line("2 开不了：" + e); return 1 }
        guard let id = cs.runs.first?.id else { return 1 }
        _ = await waitUntil(20) { !(cs.runs.first?.slot ?? "").isEmpty }
        await popup(m2, "2b-新开会话-过程.png", h: 900)
        _ = await waitUntil(600) { !(cs.runs.first(where: { $0.id == id })?.running ?? true) }
        let r1 = cs.runs.first { $0.id == id }
        line("2 第一轮：\(r1?.last?.phase ?? "?") 会话=\(r1?.slot ?? "") 回答=\(r1?.last?.answer ?? "") 错误=\(r1?.last?.error ?? "")")
        await popup(m2, "2c-新开会话-结果.png", h: 900)
        cs.reply(id, "再测一轮：请只回复 OK2。")
        _ = await waitUntil(600) { !(cs.runs.first(where: { $0.id == id })?.running ?? true) }
        let r2 = cs.runs.first { $0.id == id }
        line("2 第二轮：\(r2?.last?.phase ?? "?") 回答=\(r2?.last?.answer ?? "") 错误=\(r2?.last?.error ?? "")")
        await popup(m2, "2d-新开会话-接着说结果.png", h: 900)
        line("测试会话位置：\(r2?.slot ?? "")")
        // 3. 设置
        await shotAsync(AnyView(SettingsView().environmentObject(Store.shared).environment(\.colorScheme, .light)), 720, 1500, (dir as NSString).appendingPathComponent("3-设置-自动批准开关.png"), dark: false)
        return (st?.phase == .done && r2?.last?.phase == "done") ? 0 : 1
    }

    /// 对话卡片排版核对：各种状态标签 + 长短标题，展开和收起都截
    static func cards(_ dir: String, done: @escaping () -> Void) {
        let w = "演示工作"
        func cv(_ id: String, _ t: String, who: String, mins: Int, stage: String? = nil, tool: String = "Kiro") -> Conv {
            var c = Conv(id: id, tool: tool, session: "sess_demo_" + id, work: w, title: t, next: "看一下结论再决定下一步怎么做", who: who, size: "small", status: "open",
                         updatedAt: ISO8601DateFormatter().string(from: Date().addingTimeInterval(TimeInterval(-mins * 60))))
            c.stage = stage
            return c
        }
        let l = [cv("k1", "【测试】Kiro Crew 回复测试", who: "ai", mins: 5),
                 cv("k2", "接口超时问题排查：网关到下游服务那一段为什么会偶发超时", who: "me", mins: 300),
                 cv("k3", "周报模板调整", who: "me", mins: 5000, stage: "test"),
                 cv("k4", "发布窗口脚本改造，发布时取生产编号并校验", who: "ai", mins: 30, stage: "dev", tool: "Kiro Crew")]
        Store.shared.mutate { $0.conversations = l; $0.works = [Work(name: w, createdAt: nowString())] }
        let rs = ReplyStore.shared
        rs.routeOverride = Dictionary(uniqueKeysWithValues: l.map { ($0.id, ReplyRoute.crew(slot: "chat-1-1", cwd: "/tmp")) })
        UserDefaults.standard.set(false, forKey: "topicMode")
        let bg = Color(red: 0.07, green: 0.06, blue: 0.10)
        let m1 = NotchModel(); m1.tab = 0
        let m2 = NotchModel(); m2.tab = 0; for c in l { m2.expanded.insert(c.id) }
        Task {
            await shotAsync(AnyView(NotchExpanded(model: m1, store: Store.shared).background(bg).environment(\.colorScheme, .dark)), 460, 560, (dir as NSString).appendingPathComponent("收起.png"))
            await shotAsync(AnyView(NotchExpanded(model: m2, store: Store.shared).background(bg).environment(\.colorScheme, .dark)), 460, 1300, (dir as NSString).appendingPathComponent("展开.png"))
            UserDefaults.standard.removeObject(forKey: "topicMode")
            done()
        }
    }

    /// 走「＋ Kiro Crew」的代码路径新开一个会话、再接着说一轮，测完不删（给主人在 Kiro Crew 里看）
    static func keep(_ cwd: String) async -> Int32 {
        let cs = CrewStore.shared
        cs.setDemo([])
        if let e = cs.start(task: "【桌宠测试】请只回复 OK", cwd: cwd) { line("开不了：" + e); return 1 }
        guard let id = cs.runs.first?.id, let r1 = await waitRun(id) else { return 1 }
        line("第一轮：\(r1.last?.phase ?? "?") 会话=\(r1.slot) 回答=\(r1.last?.answer ?? "") 错误=\(r1.last?.error ?? "")")
        guard r1.last?.phase == "done" else { return 1 }
        cs.reply(id, "请只回复 OK2")
        guard let r2 = await waitRun(id) else { return 1 }
        line("第二轮：\(r2.last?.phase ?? "?") 回答=\(r2.last?.answer ?? "") 错误=\(r2.last?.error ?? "")")
        line("会话位置：\(r2.slot)")
        return r2.last?.phase == "done" ? 0 : 1
    }

    static func shotAsync(_ view: AnyView, _ w: CGFloat, _ h: CGFloat, _ path: String, dark: Bool = true) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.frame(width: w, height: h))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                win.orderOut(nil); c.resume()
            }
        }
    }

    static func snap(_ dir: String, done: @escaping () -> Void) {
        let now = Date()
        CrewStore.shared.setDemo([
            CrewRun(task: "看一下这个仓库的单元测试为什么失败，给出修复方案", cwd: "/Users/demo/Work/demo-service", trust: true, slot: "chat-1-1",
                    turns: [CrewTurn(sent: "看一下这个仓库的单元测试为什么失败，给出修复方案")], progress: "正在：Run the unit tests", at: now),
            CrewRun(task: "整理一下本周发布清单", cwd: "/Users/demo/Work/release", trust: false, slot: "chat-2-2",
                    turns: [CrewTurn(sent: "整理一下本周发布清单", phase: "asked", answer: "", asks: ["要你批准：run_command"])], at: now),
            CrewRun(task: "把 README 的安装步骤补全", cwd: "/Users/demo/Work/demo-app", trust: true, slot: "chat-3-3",
                    turns: [CrewTurn(sent: "把 README 的安装步骤补全", phase: "done", answer: "已补全安装步骤：\n1. 安装依赖\n2. 复制配置\n3. 启动服务"),
                            CrewTurn(sent: "再加一段常见问题", phase: "done", answer: "加好了「常见问题」一节，共 4 条。")], at: now),
        ])
        let rs = ReplyStore.shared
        let a = ReplySnap.demoConv("ca", "Kiro Crew 里的接口排查", "看结论")
        let b = ReplySnap.demoConv("cb", "Kiro Crew 里的发布脚本", "等 AI", who: "ai")
        let c = ReplySnap.demoConv("cc", "Kiro Crew 派出的子会话", "看结果")
        Store.shared.mutate { $0.conversations = [a, b, c]; $0.works = [Work(name: "演示工作", createdAt: nowString())] }
        rs.routeOverride = [a.id: .crew(slot: "chat-9-9", cwd: "/tmp"), b.id: .crew(slot: "chat-8-8", cwd: "/tmp"), c.id: .crewFresh(cwd: "/tmp")]
        rs.setDemo([
            a.id: ReplyState(phase: .asked, sent: "按第二种方案改", slot: "chat-9-9", asks: ["要你批准：run_command"]),
            b.id: ReplyState(phase: .running, sent: "把重试次数改成 3 次", slot: "chat-8-8", progress: "正在：Edit retry config"),
        ])
        rs.demoComposing = [c.id]
        func shot(_ view: AnyView, _ w: CGFloat, _ h: CGFloat, _ name: String, after: @escaping () -> Void) {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: view.frame(width: w, height: h))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                }
                win.orderOut(nil); after()
            }
        }
        let bg = Color(red: 0.07, green: 0.06, blue: 0.10)
        let m = NotchModel(); m.tab = 0; m.detail = "crew"
        shot(AnyView(NotchExpanded(model: m, store: Store.shared).background(bg).environment(\.colorScheme, .dark)), 460, 900, "crew-page.png") {
            let m2 = NotchModel(); m2.tab = 0
            for x in [a, b, c] { m2.expanded.insert(x.id) }
            UserDefaults.standard.set(false, forKey: "topicMode")
            shot(AnyView(NotchExpanded(model: m2, store: Store.shared).background(bg).environment(\.colorScheme, .dark)), 460, 900, "crew-convs.png") { done() }
        }
    }
}
