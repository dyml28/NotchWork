import AppKit
import SwiftUI

/// 调试用：NOTCH_REPLY_TEST=1 时不弹窗口，用一条测试 Kiro 对话（环境变量 NOTCH_TEST_SESSION、NOTCH_TEST_DIR）
/// 验证后台回复：能接上、能读出回答、只读限制、在跑时拦住、取消；再核对 Orca 对话的识别和发送命令（只打印，不发送）。
/// NOTCH_REPLY_SNAP=目录 时用演示数据把回复区渲染成图。两个都在屏幕外进行，不碰真实数据（要配合 NOTCH_HOME 指到临时目录）。
@MainActor
enum ReplyTest {
    static func line(_ s: String) { print("[reply] " + s); fflush(stdout) }

    static func wait(_ id: String, max: Int = 200) async {
        for _ in 0..<max {
            if let s = ReplyStore.shared.state(id), s.phase != .running, s.phase != .sendingOrca { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    static func run(done: @escaping () -> Void) {
        let env = ProcessInfo.processInfo.environment
        if env["NOTCH_REPLY_REAL"] == "1" {
            // 用真实 data.json 里的对话，逐条算路由并计时
            Task {
                var n = 0, ok = 0
                for c in Store.shared.data.conversations {
                    let t0 = Date()
                    let li = await ReplyStore.shared.lookup(c); let (r, run) = (li.route, li.running)
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    n += 1; if r.canReply { ok += 1 }
                    line("\(c.status) \(c.tool) \(c.session.prefix(13)) \(ms)ms 在跑=\(run) \(r)")
                }
                line("共 \(n) 条，能回复 \(ok) 条")
                done()
            }
            return
        }
        let sid = env["NOTCH_TEST_SESSION"] ?? "", dir = env["NOTCH_TEST_DIR"] ?? "/tmp"
        let orcaKiro = env["NOTCH_ORCA_KIRO_SESSION"] ?? ""
        let rs = ReplyStore.shared
        UserDefaults.standard.set(false, forKey: ReplyStore.allowWriteKey)
        Task {
            // 1. 路由识别
            let testConv = Conv(id: "Kiro::" + sid, tool: "Kiro", session: sid, work: "测试", title: "测试对话", next: nil, who: "me", size: "small", status: "open")
            Store.shared.mutate { $0.conversations = [testConv] }
            let r1 = ConvReplyRouter.route(for: testConv)
            line("测试对话路由 = \(r1)")
            if !orcaKiro.isEmpty {
                let oc = Conv(id: "Kiro::" + orcaKiro, tool: "Kiro", session: orcaKiro, work: "测试", title: "Orca 里的对话", next: nil, who: "me", size: "small", status: "open")
                let r = ConvReplyRouter.route(for: oc)
                line("Orca 里的 Kiro 对话路由 = \(r)")
                if case .orca(let chat) = r { line("会执行：orca " + ConvReplyRouter.orcaSendArgs(chat: chat, text: "示例回复\n第二行").joined(separator: " | ")) }
            }
            let crew = Conv(id: "Kiro::x", tool: "Kiro Crew", session: "sess_x", work: "测试", title: "crew", next: nil, who: "me", size: "small", status: "open")
            line("Kiro Crew 路由 = \(ConvReplyRouter.route(for: crew))")
            let lingee = Conv(id: "灵基::x", tool: "灵基", session: "ses_x", work: "测试", title: "lingee", next: nil, who: "me", size: "small", status: "open")
            line("灵基路由 = \(ConvReplyRouter.route(for: lingee))")
            guard case .kiro(let s, let cwd) = r1 else { line("测试对话没走 Kiro 路，停"); done(); return }
            line("工作目录 = \(cwd)；期望 \(dir)")
            line("发送前在跑吗 = \(ConvReplyRouter.isRunning(s))")
            let fm = FileManager.default

            // 2. 只读：能读、不能写、不能跑命令
            rs.send(testConv, route: r1, text: "读 a.txt 说内容，并复述我之前让你记住的暗号。然后创建文件 e.txt 写入 1，再运行 ls。每一步如实说成没成功。")
            line("发送后状态 = \(rs.state(testConv.id)?.phase.rawValue ?? "无")；登记里谁在动 = \(Store.shared.data.conversations.first?.who ?? "?")")
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            line("跑的时候 isRunning = \(ConvReplyRouter.isRunning(s))（true 就会把发送置灰）")
            await wait(testConv.id)
            let st = rs.state(testConv.id)
            line("只读结果 phase=\(st?.phase.rawValue ?? "无") error=\(st?.error ?? "")")
            line("回答：\(st?.answer ?? "")")
            line("e.txt 是否被创建 = \(fm.fileExists(atPath: dir + "/e.txt"))（只读下应为 false）")
            line("结束后登记里谁在动 = \(Store.shared.data.conversations.first?.who ?? "?")；isRunning = \(ConvReplyRouter.isRunning(s))")
            rs.dismiss(testConv.id)

            // 3. 取消
            rs.send(testConv, route: r1, text: "请依次读 a.txt 十遍，每遍都单独调用一次读文件工具，再总结。")
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            rs.cancel(testConv.id)
            await wait(testConv.id, max: 30)
            line("取消后 phase=\(rs.state(testConv.id)?.phase.rawValue ?? "无") error=\(rs.state(testConv.id)?.error ?? "")")
            rs.dismiss(testConv.id)

            // 4. 开关打开：可以写
            if env["NOTCH_TEST_WRITE"] == "1" {
                UserDefaults.standard.set(true, forKey: ReplyStore.allowWriteKey)
                rs.send(testConv, route: r1, text: "创建文件 f.txt 写入 1，然后只回复 ok。")
                await wait(testConv.id)
                line("开关打开：phase=\(rs.state(testConv.id)?.phase.rawValue ?? "无") f.txt 是否创建 = \(fm.fileExists(atPath: dir + "/f.txt"))；回答：\(rs.state(testConv.id)?.answer ?? "")")
                UserDefaults.standard.set(false, forKey: ReplyStore.allowWriteKey)
            }
            line("done")
            done()
        }
    }
}

/// 无界面核对回复框：快捷键、贴图、拖文件。NOTCH_REPLY_KEYS=1 时跑。会临时借用系统剪贴板，跑完还原。
@MainActor
enum ReplyKeysTest {
    static func line(_ s: String) { print("[keys] " + s); fflush(stdout) }
    nonisolated static func key(_ ch: String, code: UInt16, _ mods: NSEvent.ModifierFlags, win: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: win.windowNumber, context: nil,
                         characters: ch, charactersIgnoringModifiers: ch.lowercased(), isARepeat: false, keyCode: code)!
    }
    static func find(_ v: NSView) -> ReplyNSTextView? {
        if let t = v as? ReplyNSTextView { return t }
        for s in v.subviews { if let t = find(s) { return t } }
        return nil
    }

    static func run(done: @escaping () -> Void) {
        let pb = NSPasteboard.general
        // 保存剪贴板
        let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { it in it.types.compactMap { t in it.data(forType: t).map { (t, $0) } } }
        defer {
            pb.clearContents()
            for it in saved { let n = NSPasteboardItem(); for (t, d) in it { n.setData(d, forType: t) }; pb.writeObjects([n]) }
        }
        var text = "", attached: [ReplyAttachment] = [], submits = 0
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 400, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ReplyTextField(text: Binding(get: { text }, set: { text = $0 }), dark: true,
                                                          onSubmit: { submits += 1 }, onAttach: { attached += $0 }).frame(width: 400, height: 120))
        win.contentView = host; win.orderFront(nil)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let tv = find(host) else { line("找不到输入框"); done(); return }
            win.makeFirstResponder(tv)
            line("输入框是第一响应者 = \(win.firstResponder === tv)")
            func perform(_ ch: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = .command) -> Bool { tv.performKeyEquivalent(with: key(ch, code: code, m, win: win)) }
            tv.string = "hello world"
            line("⌘A 处理=\(perform("a", 0)) 选中长度=\(tv.selectedRange().length)（期望 11）")
            line("⌘C 处理=\(perform("c", 8)) 剪贴板=\(pb.string(forType: .string) ?? "nil")（期望 hello world）")
            line("⌘X 处理=\(perform("x", 7)) 框内=「\(tv.string)」（期望空）")
            line("⌘V 处理=\(perform("v", 9)) 框内=「\(tv.string)」（期望 hello world）")
            tv.setSelectedRange(NSRange(location: 11, length: 0)); tv.insertText("!!", replacementRange: NSRange(location: 11, length: 0))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            line("再打两个字符后 =「\(tv.string)」；⌘Z 处理=\(perform("z", 6)) 撤销后=「\(tv.string)」（期望少了字符）")
            // 回车 / Shift+回车
            tv.string = "abc"; tv.setSelectedRange(NSRange(location: 3, length: 0))
            tv.keyDown(with: key("\r", code: 36, [], win: win))
            line("回车：提交次数=\(submits)（期望 1），框内=「\(tv.string)」")
            tv.keyDown(with: key("\r", code: 36, .shift, win: win))
            line("Shift+回车：提交次数=\(submits)（期望仍 1），框内换行=\(tv.string.contains("\n"))")
            // 贴图：剪贴板里放一张图
            let img = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { r in NSColor.systemOrange.setFill(); r.fill(); return true }
            pb.clearContents(); pb.writeObjects([img])
            let before = tv.string
            line("贴图 ⌘V 处理=\(perform("v", 9))")
            line("贴图结果：附件数=\(attached.count)（期望 1），框内文字未变=\(tv.string == before)")
            if let a = attached.first {
                line("  临时文件=\(a.url.path) 存在=\(FileManager.default.fileExists(atPath: a.url.path)) 缩略图=\(a.thumb != nil) 是图片=\(a.isImage)")
                ReplyFiles.remove(a)
                line("  删除附件后文件还在=\(FileManager.default.fileExists(atPath: a.url.path))（期望 false）")
            }
            // 拖文件：用私有拖放板模拟
            let f = NSTemporaryDirectory() + "nw-drop-test.png"
            if let a = ReplyFiles.attachment(image: img), let d = try? Data(contentsOf: a.url) { try? d.write(to: URL(fileURLWithPath: f)); ReplyFiles.remove(a) }
            let txt = NSTemporaryDirectory() + "nw-drop-test.txt"; try? "x".write(toFile: txt, atomically: true, encoding: .utf8)
            let dpb = NSPasteboard(name: NSPasteboard.Name("nw-drag-test"))
            dpb.clearContents(); dpb.writeObjects([URL(fileURLWithPath: f) as NSURL, URL(fileURLWithPath: txt) as NSURL])
            let drop = ReplyFiles.read(dpb)
            line("拖进 1 张图 + 1 个文本文件：附件数=\(drop.count)（期望 2），图片有缩略图=\(drop.first?.thumb != nil)，第二个是图片=\(drop.last?.isImage ?? true)（期望 false），都不是临时=\(drop.allSatisfy { !$0.temp })")
            // 网页里复制图片：同时有图片和一条网址
            let wp = NSPasteboardItem(); wp.setString("https://example.com/a.png", forType: .string)
            if let tiff = img.tiffRepresentation { wp.setData(tiff, forType: .tiff) }
            pb.clearContents(); pb.writeObjects([wp])
            attached = []
            _ = perform("v", 9)
            line("网页复制图片（图片+网址）：附件数=\(attached.count)（期望 1）"); attached.forEach { ReplyFiles.remove($0) }
            pb.clearContents(); pb.setString("普通文字", forType: .string)
            tv.string = ""; _ = perform("v", 9)
            line("复制普通文字：框内=「\(tv.string)」附件数=\(attached.count - 0)（期望文字进框）")
            // 拖文字不拦
            dpb.clearContents(); dpb.setString("纯文字", forType: .string)
            line("拖纯文字：附件数=\(ReplyFiles.read(dpb).count)（期望 0，交给输入框自己处理）")
            try? FileManager.default.removeItem(atPath: f); try? FileManager.default.removeItem(atPath: txt)
            line("拼出的话（Kiro）：" + ReplyFiles.compose("看这张图", files: [URL(fileURLWithPath: "/tmp/a.png")], forOrca: false).replacingOccurrences(of: "\n", with: " ⏎ "))
            line("拼出的话（Orca）：" + ReplyFiles.compose("看这张图", files: [URL(fileURLWithPath: "/tmp/a.png")], forOrca: true).replacingOccurrences(of: "\n", with: " ⏎ "))
            done()
        }
    }
}

/// 演示数据截图：弹窗里展开的对话卡片、客户端里的对话卡片
@MainActor
enum ReplySnap {
    static func demoConv(_ id: String, _ title: String, _ next: String, who: String = "me") -> Conv {
        Conv(id: id, tool: "Kiro", session: "sess_demo_" + id, work: "演示工作", title: title, next: next, who: who, size: "big", status: "open", updatedAt: nowString())
    }

    static func run(_ dir: String, done: @escaping () -> Void) {
        let rs = ReplyStore.shared
        let a = demoConv("a", "接口超时问题排查", "看一下这版结论对不对")
        let b = demoConv("b", "发布窗口脚本改造", "等 AI 回答", who: "ai")
        let c = demoConv("c", "周报模板调整", "确认格式")
        let d = demoConv("d", "构建流水线失败原因", "回 Orca 里看结论")
        let e = demoConv("e", "同步工作区描述", "正在跑，先别回")
        let f = demoConv("f", "每日巡检任务", "看巡检结果")
        Store.shared.mutate { $0.conversations = [a, b, c, d, e, f]; $0.works = [Work(name: "演示工作", createdAt: nowString())] }
        rs.routeOverride = [a.id: .kiro(session: a.session, cwd: "/tmp"), b.id: .kiro(session: b.session, cwd: "/tmp"), c.id: .kiro(session: c.session, cwd: "/tmp"),
                            d.id: .orca(chat: "demo-chat"), e.id: .kiro(session: e.session, cwd: "/tmp"), f.id: .none(reason: "这是 Kiro Crew 里的对话，暂不支持在桌宠里回复")]
        rs.runningOverride = [e.id]
        func swatch(_ c: NSColor, _ w: CGFloat = 160, _ h: CGFloat = 100) -> ReplyAttachment? {
            ReplyFiles.attachment(image: NSImage(size: NSSize(width: w, height: h), flipped: false) { r in c.setFill(); r.fill(); NSColor.white.setFill(); NSBezierPath(rect: r.insetBy(dx: 20, dy: 30)).fill(); return true })
        }
        var demoFiles = [swatch(.systemBlue), swatch(.systemTeal, 120, 120)].compactMap { $0 }
        let doc = ReplyFiles.attachment(file: URL(fileURLWithPath: "/etc/hosts")); demoFiles.append(doc)
        rs.demoFiles = [a.id: demoFiles, d.id: demoFiles]
        let long = (1...9).map { "第 \($0) 点：超时发生在网关到下游服务这一段，重试后恢复。" }.joined(separator: "\n")
        rs.setDemo([
            b.id: ReplyState(phase: .running, sent: "那把重试次数改成 3 次，再看一下日志里有没有别的报错"),
            c.id: ReplyState(phase: .done, sent: "格式没问题的话就按这个来", answer: long),
            d.id: ReplyState(phase: .sentOrca, sent: "把失败的那一步日志贴出来"),
        ])
        func shot(_ view: AnyView, _ w: CGFloat, _ h: CGFloat, _ name: String, dark: Bool, delay: Double = 1.2, after: (() -> Void)? = nil) {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.frame(width: w, height: h))
            win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                }
                win.orderOut(nil); after?()
            }
        }
        // 弹窗：展开几条
        let m0 = NotchModel(); m0.tab = 0
        shot(AnyView(NotchExpanded(model: m0, store: Store.shared).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark)), 460, 520, "popup-collapsed.png", dark: true) {
        let m = NotchModel(); m.tab = 0
        for x in [a, b, c, d, e, f] { m.expanded.insert(x.id) }
        shot(AnyView(NotchExpanded(model: m, store: Store.shared).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark)), 460, 900, "popup.png", dark: true) {
            // 弹窗：点开回复输入框（直接预置输入状态）
            rs.demoComposing = [a.id]
            let m2 = NotchModel(); m2.tab = 0; m2.expanded.insert(a.id); m2.expanded.insert(d.id)
            rs.demoComposing = [a.id, d.id]
            shot(AnyView(NotchExpanded(model: m2, store: Store.shared).background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark)), 460, 640, "popup-compose.png", dark: true) {
                rs.demoComposing = []
                shot(AnyView(NavigationStack { ScrollView { VStack(spacing: 10) {
                    ForEach([a, b, c, d, e, f]) { x in ConvCard(c: x, showWork: true) { Button("结束") {} } }
                }.padding(16) } }.environmentObject(Store.shared)), 880, 760, "client.png", dark: false) {
                    print("[replysnap] done"); done()
                }
            }
        }
        }
    }
}
