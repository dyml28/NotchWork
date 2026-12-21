import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var notch: PetController!
    let nav = ClientNav()

    private var docsWait: DocsWaitPanel?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // 测试用：只看「等文稿授权」的提示长什么样（屏幕外渲染）
        if let d = ProcessInfo.processInfo.environment["NOTCH_DOCSGATE_SNAP"] { DocsGateTest.snap(d) { NSApp.terminate(nil) }; return }
        // 数据在「文稿」里：先在后台试读一次，系统在问权限时先放出小龙和提示，不让整个界面卡住
        guard DocsGate.needed else { launch(); return }
        DocsGate.run(waiting: { [weak self] in
            let w = DocsWaitPanel(); w.show(); self?.docsWait = w
        }, ready: { [weak self] r in
            self?.docsWait?.close(); self?.docsWait = nil
            if case .denied = r {
                ActionStore.osaNotify(appName + "读不到数据", "没允许访问「文稿」。到 系统设置 → 隐私与安全性 → 文件与文件夹 里打开「\(appName)」的「文稿」，再重开桌宠")
            }
            self?.launch()
        })
    }

    private func launch() {
        _ = Store.shared
        // 调试用：NOTCH_SNAP=目录 时只在屏幕外渲染备忘界面、走一遍流程，然后退出
        if let d = ProcessInfo.processInfo.environment["NOTCH_ICON"] { DragonSnap.runIcon(d) { NSApp.terminate(nil) }; return }
        // 正式入口：--digest-now 不开界面立即整理一次，跑完退出
        if DigestCLI.requested { DigestCLI.runNow { code in fflush(stdout); exit(code) }; return }
        // 测试用：只开后台入口，不显示小龙（必须配合 NOTCH_HOME 指到测试目录）
        if HubOnly.requested { HubOnly.run(); return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_RUNTIME_TEST"] { RuntimeTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_CREW_TEST"] { CrewTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_WORKITEMS_TEST"] { WorkItemsTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_YZJ_TEST"] { YzjSelfTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_ASSIST_TEST"] { AssistantTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if ProcessInfo.processInfo.environment["NOTCH_PERF_TEST"] == "1" { PerfTest.run { fflush(stdout); exit(0) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_MD_TEST"] { MarkdownTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_MEMORY_TEST"] { MemoryTest.run(m) { code in fflush(stdout); exit(code) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_DIGEST_TEST"] { DigestTest.run(m) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_DRAGON_SNAP"] { DragonSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_QUICK_SNAP"] { QuickNoteSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_SNAP"] { NoteSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_CLIENTSCALE_TEST"] { ClientScaleTest.run(d) { code in fflush(stdout); exit(code) }; return }
        if ProcessInfo.processInfo.environment["NOTCH_CLIENTWIN_TEST"] == "1" { ClientWinTest.run { code in fflush(stdout); exit(code) }; return }
        if ProcessInfo.processInfo.environment["NOTCH_DRAG_TEST"] == "1" { DragTest.run { NSApp.terminate(nil) }; return }
        if ProcessInfo.processInfo.environment["NOTCH_REPLY_KEYS"] == "1" { ReplyKeysTest.run { NSApp.terminate(nil) }; return }
        if ProcessInfo.processInfo.environment["NOTCH_REPLY_TEST"] == "1" { ReplyTest.run { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_REPLY_SNAP"] { ReplySnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_TODO_SNAP"] { TodoSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_ACT_SNAP"] { ActionSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_ACTEDIT_SNAP"] { ActionEditSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_ACTGEN_SNAP"] { ActionGenSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_PARAM_SNAP"] { ParamSnap.run(d) { NSApp.terminate(nil) }; return }
        if let sid = ProcessInfo.processInfo.environment["NOTCH_LINGEE_TEST"] { LingeeTest.run(session: sid, matchId: ProcessInfo.processInfo.environment["NOTCH_LINGEE_MATCH"] ?? "", done: { NSApp.terminate(nil) }); return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_LINGEE_SNAP"] { LingeeSnap.run(d) { NSApp.terminate(nil) }; return }
        if let m = ProcessInfo.processInfo.environment["NOTCH_TOPIC_TEST"] { TopicTest.run(m) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_QUOTE_SNAP"] { QuoteSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_CONV_SNAP"] { ConvSnap.run(d) { NSApp.terminate(nil) }; return }
        if let d = ProcessInfo.processInfo.environment["NOTCH_RUN_SNAP"] { RunSnap.run(d) { NSApp.terminate(nil) }; return }
        // 调试用：带 NOTCH_PAGE=页面名 启动时直接打开客户端的这一页，方便截图核对
        if let p = ProcessInfo.processInfo.environment["NOTCH_PAGE"], let pg = Page(rawValue: p) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.nav.page = pg; self?.openClient(work: nil) }
        }
        // 程序坞图标常驻：正式启动就切成普通应用，关客户端窗口也不切回去，只有退出应用才消失
        // （各种测试 / 截图模式在上面就返回了，仍是无图标的附属模式；Info.plist 里的 LSUIElement 也是为了它们）
        NSApp.setActivationPolicy(.regular)
        CodeReports.shared.start()
        if ProcessInfo.processInfo.environment["NOTCH_HOME"] == nil { DailyTasks.shared.start() }
        // 找命令用的登录 shell PATH：后台问一次，问到了再刷新一遍工具状态
        // 问到了再检测装了的 AI 能不能用（后台、有缓存，弹窗只读结果）
        ToolFinder.warmUp { Task { @MainActor in ToolsStore.shared.tick += 1; ToolsStore.shared.checkHealth(); YzjSelfChat.shared.refresh() } }
        // 后台入口：命令行 notchctl 和「助手」页签的 bot 都通过它读写桌宠里的数据
        if let e = HubServer.shared.start() { NSLog("后台入口没起来：%@", e) }
        NotificationCenter.default.addObserver(forName: .openSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.nav.page = .settings; self.openClient(work: nil) }
        }
        ActionStore.shared.onOpenChat = { [weak self] rid in self?.nav.actionRun = rid; self?.nav.page = .actions; self?.openClient(work: nil) }
        TopicStore.shared.start()
        // 云之家里发给自己的消息交给总管（设置里开了才查）
        YzjSelfChat.shared.start()
        notch = PetController(onOpenClient: { [weak self] work in self?.openClient(work: work) },
                              onOpenNotes: { [weak self] in self?.nav.page = .notes; self?.openClient(work: nil) },
                              onOpenActions: { [weak self] in self?.nav.page = .library; self?.openClient(work: nil) })
    }

    /// 点程序坞图标、或再次打开 App（比如在访达里双击）时：客户端没开就打开，开着就叫到前面
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openClient(work: nil); return true
    }

    /// 关掉最后一个窗口不退出：小龙照常在，程序坞图标也在
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 客户端窗口（记位置、叫到前面、拖动交给系统，见 ClientWindow.swift）
    private lazy var client: ClientWindowController = {
        let c = ClientWindowController { [nav] in AnyView(ClientRoot(nav: nav)) }
        // 关窗口不动程序坞图标（事项189）：应用照常运行，小龙还在，点图标再打开
        return c
    }()

    func openClient(work: String?) {
        if let w = work { nav.work = w; nav.page = .work }
        client.show()
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
