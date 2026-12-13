import AppKit
import SwiftUI

// MARK: - 启动时等「访问文稿」授权，不让界面卡死
// 数据在 ~/Documents/个人工作台，系统把「文稿」当隐私目录：第一次读时会弹「想访问文稿文件夹中的文件」，
// 主人点之前，读文件的那条线程一直停着。以前是主线程一上来就读，于是小龙、面板全卡住不出来。
// 现在：先在后台线程试读一次；很快读完（已经允许过）就照常启动，看不出差别；
// 一时读不完（系统在问），先把小龙放出来，旁边一个小提示框说在等什么，点完允许再接着启动；
// 被拒绝时也照常启动（数据是空的），提示去系统设置里打开。

enum DocsGate {
    enum Result: Equatable { case ok, denied(String) }

    /// 数据放在「文稿」里才需要等（测试用 NOTCH_HOME 指到别处时不用）
    static var needed: Bool {
        let docs = (NSHomeDirectory() as NSString).appendingPathComponent("Documents")
        return Paths.home.hasPrefix(docs + "/") && ProcessInfo.processInfo.environment["NOTCH_HOME"] == nil
    }

    /// 在后台试读一次数据目录（会触发系统授权；授权框没点之前这条线程一直停着）
    static func probe(_ dir: String = Paths.home) -> Result {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            _ = try fm.contentsOfDirectory(atPath: dir)
            return .ok
        } catch {
            let e = error as NSError
            let denied = e.code == NSFileReadNoPermissionError || e.code == NSFileWriteNoPermissionError
                || (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == Int(EPERM)
            return denied ? .denied("没有权限读「文稿/个人工作台」") : .ok
        }
    }

    /// 先试读；quick 秒内读完就直接 ready，否则先显示 waiting，读完再 ready
    @MainActor
    static func run(quick: TimeInterval = 0.8, probe: @escaping @Sendable () -> Result = { DocsGate.probe() },
                    waiting: @escaping @MainActor () -> Void, ready: @escaping @MainActor (Result) -> Void) {
        final class State: @unchecked Sendable { var done = false; var shown = false }
        let st = State()
        DispatchQueue.global(qos: .userInitiated).async {
            let r = probe()
            DispatchQueue.main.async { MainActor.assumeIsolated { st.done = true; ready(r) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + quick) {
            MainActor.assumeIsolated { if !st.done { st.shown = true; waiting() } }
        }
    }
}

/// 等授权时先放出来的小龙 + 旁边的提示框（不读任何数据）
@MainActor
final class DocsWaitPanel {
    private var pet: FloatPanel?
    private var tip: NSPanel?

    func show() {
        let (w, dragon) = PetController.makePetWindow()
        let origin = PetController.restoredOrigin(saved: UserDefaults.standard.string(forKey: PetController.originKey),
                                                  visibleFrames: NSScreen.screens.map(\.visibleFrame), main: NSScreen.main?.visibleFrame) ?? .zero
        w.setFrameOrigin(origin)
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: origin.x + 60, y: origin.y + 60)) } ?? NSScreen.main
        dragon.setFacingLeft(origin.x + DragonView.size.width / 2 > (screen?.frame.midX ?? 0))
        w.orderFrontRegardless()
        pet = w

        let size = NSSize(width: 300, height: 92)
        let t = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        t.isFloatingPanel = true
        t.level = .floating
        t.backgroundColor = .clear
        t.isOpaque = false
        t.hasShadow = true
        t.contentView = NSHostingView(rootView: DocsWaitTip())
        let leftSide = origin.x > (screen?.frame.midX ?? 0)
        t.setFrameOrigin(NSPoint(x: leftSide ? origin.x - size.width - 6 : origin.x + DragonView.size.width + 6, y: origin.y + 8))
        t.orderFrontRegardless()
        tip = t
    }

    func close() { pet?.orderOut(nil); tip?.orderOut(nil); pet = nil; tip = nil }
}

struct DocsWaitTip: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("小龙在等你点「允许」").font(.system(size: 13, weight: .semibold))
            Text("系统在问能不能读「文稿/个人工作台」里的数据。点了允许，面板马上就能用；以后重装不会再问。")
                .font(.system(size: 11)).foregroundStyle(Color(white: 0.75)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 300, height: 92, alignment: .leading)
        .foregroundStyle(.white)
        .background(Color(red: 0.10, green: 0.09, blue: 0.14).opacity(0.97), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0.65, green: 0.55, blue: 1).opacity(0.3)))
    }
}
