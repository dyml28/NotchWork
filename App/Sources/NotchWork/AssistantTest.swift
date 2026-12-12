import AppKit
import SwiftUI

/// 测试用：NOTCH_ASSIST_TEST=kiro|lingee|snap 时不显示小龙，必须配合 NOTCH_HOME 指到测试目录。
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
            print("  小助手[\(m.helper ?? "")] \(m.status ?? "") 任务：\(m.task ?? "")")
            for c in m.calls ?? [] { print("    命令（\(c.status)\(c.auth.isEmpty ? "" : "，" + c.auth)）：\(AsstHelperCard.short(c.command))") }
            print("    交回：\(m.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(400))")
        }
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
                AsstMsg(role: .perm, text: "备忘小助手想做一件需要你确认的事", helper: "note", status: "pending", command: "cat ~/Documents/个人工作台/data.json", reason: "不是桌宠自己的命令行，要你点头"),
            ], busy: true, phase: "")
            shot(m, dir, "assist-running.png") {
                s.setDemo([
                    AsstMsg(role: .user, text: "记一条备忘：周五前交周报；再看看我有几条待测"),
                    AsstMsg(role: .helper, text: "新建了一条备忘「周五前交周报」（编号 3fa2c1d0e9b4）。", helper: "note", task: "新建一条备忘：周五前交周报", status: "done",
                            calls: [AsstCall(id: "1", title: "", command: cli + " note add --text 周五前交周报", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .helper, text: "待测清单里现在有 3 条，最久的一条挂了 4 天：桌宠云之家页签。", helper: "conv", task: "数一下待测有几条，列出标题", status: "done",
                            calls: [AsstCall(id: "2", title: "", command: cli + " conv tests", status: "completed", auth: "自动允许")]),
                    AsstMsg(role: .boss, text: "都办好了：\n- 记了一条备忘「周五前交周报」\n- 你现在有 **3 条待测**，最久的是「桌宠云之家页签」，挂了 4 天", backend: "kiro"),
                ])
                shot(m, dir, "assist-done.png") { done(0) }
            }
        }
    }
}
