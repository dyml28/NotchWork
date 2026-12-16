import AppKit
import SwiftUI

/// 测试用：NOTCH_ASSIST_TEST=kiro|lingee|snap|unit 时不显示小龙，必须配合 NOTCH_HOME 指到测试目录。
///   unit：不跑 AI，检查 bot 名单读取、调用链（防绕圈、层数上限）、授权判断、bot ask 的令牌校验，打印每项结果，有失败退出码 1。
///   kiro / lingee：起后台入口，用这个底层依次发 NOTCH_ASSIST_PROMPTS（用 || 分隔）里的话，打印每一轮分派给了谁、调了哪些命令、总管怎么汇报。
///                  确认卡一律自动拒绝并打印出来（测试里不该出现）。设了 NOTCH_ASSIST_SNAP=目录 时最后把页签渲染成图。
///   snap：不跑 AI，用演示消息把页签各种样子渲染成图（NOTCH_ASSIST_SNAP=目录）。
@MainActor
enum AssistantTest {
    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["NOTCH_HOME"], home.hasPrefix("/tmp") || home.hasPrefix("/private") || home.contains("/T/") else {
            print("[assist] 要把 NOTCH_HOME 指到临时目录再跑"); done(2); return
        }
        ActionStore.shared.quiet = true
        TopicStore.shared.paused = true
        PendingStore.shared.reload()
        let snapDir = env["NOTCH_ASSIST_SNAP"]
        if mode == "snap" { demoSnaps(snapDir ?? home, done: done); return }
        if mode == "unit" { Task { done(await unit()) }; return }
        guard let b = AssistBackend(rawValue: mode) else { print("[assist] 不认识的底层 \(mode)"); done(2); return }
        if let e = HubServer.shared.start() { print("[assist] 后台入口起不来：\(e)"); done(1); return }
        let s = AssistantStore.shared
        s.backend = b
        s.clear()
        s.autoAnswer = false
        let prompts = (env["NOTCH_ASSIST_PROMPTS"] ?? "我有几条待测？").components(separatedBy: "||").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task {
            for p in prompts {
                let start = s.messages.count
                let t0 = Date()
                print("\n[assist] ===== \(b.label)：\(p)")
                s.send(p)
                let ok = await Hub.wait(900) { !s.busy }
                print("[assist] 用时 \(Int(Date().timeIntervalSince(t0))) 秒" + (ok ? "" : "（超时）"))
                for m in s.messages[start...] { dump(m) }
                fflush(stdout)
            }
            s.saveNow()
            if let d = snapDir {
                let m = NotchModel(); m.tab = 6
                shot(m, d, "assist-\(b.rawValue).png") { done(0) }
            } else { done(0) }
        }
    }

    static func dump(_ m: AsstMsg) {
        switch m.role {
        case .user: print("  主人：\(m.text)")
        case .boss: print("  总管：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
        case .error: print("  出错：\(m.text)")
        case .perm: print("  确认卡（\(m.status ?? "")）：\(m.command ?? "") | \(m.reason?.prefix(80) ?? "")")
        case .helper:
            print("  bot[\(m.helper ?? "")]\(m.caller.map { "（被 \($0) 叫来）" } ?? "") \(m.status ?? "") 任务：\(m.task ?? "")")
            for c in m.calls ?? [] { print("    命令（\(c.status)\(c.auth.isEmpty ? "" : "，" + c.auth)）：\(AsstHelperCard.short(c.command))") }
            print("    交回：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(400))")
        }
    }

    /// 不跑 AI 的检查：名单读取、调用链、授权、令牌
    static func unit() async -> Int32 {
        var fails = 0
        func ok(_ name: String, _ c: Bool, _ detail: String = "") {
            print((c ? "  ✓ " : "  ✗ ") + name + (c || detail.isEmpty ? "" : "  —— " + detail)); if !c { fails += 1 }
        }
        let fm = FileManager.default
        let dir = AssistFiles.helpers
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 测试目录里：仓库自带的说明文件 + 一个自定义 bot + 一个旧格式 + 一个不合规的文件名
        let custom = "---\nname: 周报 bot\nbrief: 汇总待测和备忘写一句话进展\ncaps: note, conv\n---\n# 周报 bot\n\n要数据就叫别的 bot。\n"
        try? custom.write(toFile: dir + "/weekly.md", atomically: true, encoding: .utf8)
        try? "# 老格式 bot\n\n> 没有文件头的旧说明\n".write(toFile: dir + "/oldie.md", atomically: true, encoding: .utf8)
        try? "# 坏名字\n".write(toFile: dir + "/bad name.md", atomically: true, encoding: .utf8)
        try? "---\nname: 只会叫人\nbrief: 没有能力\n---\n正文\n".write(toFile: dir + "/caller.md", atomically: true, encoding: .utf8)

        print("\n[名单从说明文件读]")
        let all = AssistFiles.all
        let keys = all.map(\.key)
        ok("内置 bot 都在、排在前面", Array(keys.prefix(5)) == AssistFiles.builtinOrder, keys.joined(separator: ","))
        ok("内置 bot 标了内置、能力是同名命令组", AssistFiles.builtinOrder.allSatisfy { k in all.first { $0.key == k }.map { $0.builtin && $0.caps == [k] } ?? false })
        ok("内置 bot 名字改成「… bot」", all.first { $0.key == "note" }?.name == "备忘 bot", all.first { $0.key == "note" }?.name ?? "")
        let w = all.first { $0.key == "weekly" }
        ok("新放的文件就是一个新 bot（名字、职责、能力）", w?.name == "周报 bot" && w?.brief == "汇总待测和备忘写一句话进展" && w?.caps == ["note", "conv"] && w?.builtin == false)
        ok("文件头不进正文", !(w?.body.contains("caps:") ?? true))
        let o = all.first { $0.key == "oldie" }
        ok("旧格式也认（# 名字、> 职责、没有能力）", o?.name == "老格式 bot" && o?.brief == "没有文件头的旧说明" && o?.caps == [])
        ok("总管说明不算 bot、坏文件名不算", !keys.contains("coordinator") && !keys.contains("bad name"))
        ok("caps 里不认识的命令组会丢掉", AssistFiles.parse(key: "x", text: "---\ncaps: note, rm, worktrack\n---\n").caps == ["note"])
        ok("总管说明里列出了新 bot", AssistFiles.coordinator()?.contains("weekly（周报 bot）") ?? false)
        let hs = w.map { AssistFiles.helperSystem($0, token: "tok123", chain: ["conv", "weekly"]) } ?? ""
        ok("bot 说明里有怎么叫别的 bot（带令牌）", hs.contains("bot ask --from tok123 --to"))
        ok("bot 说明里列了别的 bot、不列自己", hs.contains("- note（备忘 bot，内置）") && !hs.contains("- weekly（"))
        ok("被叫来的 bot 知道是谁叫的", hs.contains("对话 bot 交给你的"))
        ok("总管的分派认新 bot、也认 helper 旧写法", AssistantStore.parsePlan(#"{"tasks":[{"bot":"weekly","task":"a"},{"helper":"note","task":"b"},{"bot":"nobody","task":"c"}]}"#)
            == .tasks([.init(helper: "weekly", task: "a"), .init(helper: "note", task: "b")]))

        print("\n[调用链]")
        let known = keys
        ok("A 叫 B 可以", AssistChain.check(chain: ["conv"], to: "note", known: known) == nil)
        ok("两层再叫第三层可以", AssistChain.check(chain: ["weekly", "conv"], to: "note", known: known) == nil)
        ok("叫自己拒绝", AssistChain.check(chain: ["note"], to: "note", known: known)?.contains("已经在这条调用链上") ?? false)
        ok("A→B→A 拒绝并说原因", AssistChain.check(chain: ["conv", "note"], to: "conv", known: known)?.contains("对话 bot → 备忘 bot → 对话 bot") ?? false,
           AssistChain.check(chain: ["conv", "note"], to: "conv", known: known) ?? "")
        ok("已经 3 层再往下叫拒绝", AssistChain.check(chain: ["weekly", "conv", "note"], to: "todo", known: known)?.contains("最多 3 层") ?? false)
        ok("叫不存在的 bot 拒绝", AssistChain.check(chain: ["conv"], to: "ghost", known: known)?.contains("没有叫「ghost」") ?? false)

        print("\n[授权]")
        let cli = HubPaths.cliCommand
        ok("bot 跑自己能力里的命令：自动允许", AssistPolicy.decide(cli + " note add --text 'x'", helper: "note") == .allow)
        ok("bot 跑别人的命令组：要主人点头", AssistPolicy.decide(cli + " conv list", helper: "note") == .ask)
        ok("任何 bot 叫别的 bot：自动允许", AssistPolicy.decide(cli + " bot ask --from t --to conv --task '数一下待测'", helper: "note") == .allow
           && AssistPolicy.decide(cli + " bot wait --from t --id 1", helper: "caller") == .allow)
        ok("自定义 bot 按 caps 放行（两组都行）", AssistPolicy.decide(cli + " conv tests", helper: "weekly") == .allow && AssistPolicy.decide(cli + " note list", helper: "weekly") == .allow)
        ok("自定义 bot 能力外的组：要主人点头", AssistPolicy.decide(cli + " action list", helper: "weekly") == .ask)
        ok("没有能力的 bot 跑数据命令：要主人点头", AssistPolicy.decide(cli + " note list", helper: "caller") == .ask)
        ok("bot ask 拼了管道：要主人点头", AssistPolicy.decide(cli + " bot ask --from t --to conv --task x | cat", helper: "note") == .ask)
        ok("worktrack 一律拒绝", AssistPolicy.decide("python3 ~/Documents/个人工作台/bin/worktrack.py works", helper: "note") != .allow)

        print("\n[bot ask 入口]")
        let r1 = await Hub.handle("bot", "ask", ["from": "not-a-token", "to": "note", "task": "x"])
        ok("令牌不对的拒绝", (r1["ok"] as? Bool) == false && "\(r1["error"] ?? "")".contains("只能由「助手」页签里正在干活的 bot"), "\(r1)")
        let r2 = await Hub.handle("bot", "list", [:])
        let bl = ((r2["result"] as? [String: Any])?["bots"] as? [[String: Any]]) ?? []
        ok("bot list 列出名单（含新 bot）", bl.contains { ($0["key"] as? String) == "weekly" }, "\(r2)")

        for f in ["weekly", "oldie", "bad name", "caller"] { try? fm.removeItem(atPath: dir + "/\(f).md") }
        print("\n[assist] unit：\(fails == 0 ? "全部通过" : "失败 \(fails) 项")")
        return fails == 0 ? 0 : 1
    }

    static func shot(_ model: NotchModel, _ dir: String, _ name: String, w: CGFloat = 690, h: CGFloat = 720, then: @escaping () -> Void) {
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host
        win.alphaValue = 0
        win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                print("[assist] 截图 \(name)")
            }
            win.orderOut(nil)
            then()
        }
    }

    /// 演示消息：空白页、分派中（含确认卡）、做完汇报（命令展开看不了，只看收起的样子）
    static func demoSnaps(_ dir: String, done: @escaping (Int32) -> Void) {
        let s = AssistantStore.shared
        let cli = HubPaths.cli
        s.setDemo([])
        let m = NotchModel(); m.tab = 6
        shot(m, dir, "assist-empty.png") {
            s.setDemo([
                AsstMsg(role: .user, text: "记一条备忘：周五前交周报；再看看我有几条待测"),
                AsstMsg(role: .helper, text: "", helper: "note", task: "新建一条备忘：周五前交周报", status: "running",
                        calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "in_progress", auth: "自动允许")]),
                AsstMsg(role: .helper, text: "待测清单里现在有 3 条：……", helper: "conv", task: "数一下待测有几条，列出标题", status: "done",
                        calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", output: "{\"ok\":true,\"result\":{\"count\":3,…}}", auth: "自动允许")]),
                AsstMsg(role: .perm, text: "备忘 bot 想做一件需要你确认的事", helper: "note", status: "pending", command: "cat ~/Documents/个人工作台/data.json", reason: "不是桌宠自己的命令行，要你点头"),
            ], busy: true, phase: "")
            shot(m, dir, "assist-running.png") {
                s.setDemo([
                    AsstMsg(role: .user, text: "记一条备忘：周五前交周报；再看看我有几条待测"),
                    AsstMsg(role: .helper, text: "新建了一条备忘「周五前交周报」（编号 3fa2c1d0e9b4）。", helper: "note", task: "新建一条备忘：周五前交周报", status: "done",
                            calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .helper, text: "待测清单里现在有 3 条，最久的一条挂了 4 天：桌宠备忘页签。", helper: "conv", task: "数一下待测有几条，列出标题", status: "done",
                            calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .boss, text: "都办好了：\n- 记了一条备忘「周五前交周报」\n- 你现在有 **3 条待测**，最久的是「桌宠备忘页签」，挂了 4 天", backend: "kiro"),
                ])
                shot(m, dir, "assist-done.png") {
                    // bot 叫 bot：对话 bot 数完待测，叫备忘 bot 记一条
                    let p = AsstMsg(role: .helper, text: "待测有 3 条，已经叫备忘 bot 记成一条备忘（编号 7c1e0a9b2d44）。", helper: "conv", task: "数一下待测，记成一条备忘提醒我", status: "done",
                                    calls: [AsstCall(id: "3", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许"),
                                            AsstCall(id: "4", title: "", command: cli + " bot ask --from 1a2b --to note --task '记一条备忘：还有 3 条待测'", status: "completed", auth: "自动允许")])
                    s.setDemo([
                        AsstMsg(role: .user, text: "数一下待测，记成一条备忘提醒我"),
                        p,
                        AsstMsg(role: .helper, text: "新建了一条备忘「还有 3 条待测」（编号 7c1e0a9b2d44）。", helper: "note", task: "记一条备忘：还有 3 条待测", status: "done",
                                calls: [AsstCall(id: "5", title: "", command: cli + " note add --text '还有 3 条待测'", status: "completed", auth: "自动允许")], parent: p.id, caller: "conv"),
                        AsstMsg(role: .boss, text: "待测现在有 **3 条**；对话 bot 已经叫备忘 bot 记了一条「还有 3 条待测」。", backend: "kiro"),
                    ])
                    shot(m, dir, "assist-chain.png") { done(0) }
                }
            }
        }
    }
}
