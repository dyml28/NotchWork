import AppKit
import SwiftUI

// MARK: - 客户端窗口
//
// 1. 记住位置和尺寸：拖完、改完大小、关窗时存一次；下次（包括重启应用后）在原处、按原尺寸打开。
//    存的位置已经不在任何一块屏幕上（比如拔了外接屏），就回到主屏中间的默认大小。
// 2. 窗口已经开着（被挡住或最小化了）再点「打开客户端」：只把它叫到前面，不新建、不挪位置。
// 3. 拖动：窗口顶部一条透明的拖动条，按下后直接交给系统拖（performDrag）。
//    以前顶部被界面内容盖住，拖窗口要靠应用自己一帧帧跟鼠标；应用刚从后台小工具切成前台应用、
//    或界面在刷新时会卡零点几秒，窗口就跟不上鼠标、卡完再一下跳过去，看起来就是「乱飘」。
//    系统拖动不经过应用自己，应用卡不卡都跟手。
// 4. 窗口大小只由这里管：界面（SwiftUI）不再自动改窗口的大小和最小尺寸，拖动中途不会被它改位置。

/// 顶部拖动条：按下交给系统拖窗口；双击按系统设置（缩放 / 最小化 / 不动）
final class TitleDragStrip: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        if e.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
            case "Minimize": w.miniaturize(nil)
            case "None": break
            default: w.zoom(nil)
            }
            return
        }
        w.performDrag(with: e)
    }
}

@MainActor
final class ClientWindowController: NSObject, NSWindowDelegate {
    static let frameKey = "clientWindowFrame"
    /// 以前用系统自动存的位置（setFrameAutosaveName），第一次升级时从这里接过来
    static let legacyKey = "NSWindow Frame ClientWindow"
    static let defaultSize = NSSize(width: 1000, height: 660)
    static let minSize = NSSize(width: 860, height: 560)
    /// 顶部拖动条的高度：盖住红绿灯那一行，下面的标题和按钮从 34 点开始，不受影响
    static let dragStripHeight: CGFloat = 30

    private(set) var window: NSWindow?
    private let makeRoot: () -> AnyView
    /// 测试时不切换前台 / 后台应用、不抢焦点
    var activates = true
    var onClose: () -> Void = {}
    /// 核对用：窗口建好、显示之前调一次（设成透明、不接鼠标）
    var prepare: ((NSWindow) -> Void)?

    init(root: @escaping () -> AnyView) { makeRoot = root }

    /// 打开客户端：没有就建（在记住的位置），有就叫到前面（最小化的先还原），不动位置
    func show() {
        let w = window ?? make()
        if w.isMiniaturized { w.deminiaturize(nil) }
        if activates {
            NSApp.setActivationPolicy(.regular)
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            w.orderFront(nil)
        }
    }

    private func make() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = appName
        // 标题栏透明、不显示标题：左侧菜单顶到窗口最上面，应用名写在菜单顶上
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = false
        w.contentMinSize = Self.minSize
        let box = NSView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        let host = NSHostingView(rootView: makeRoot())
        // 界面不自动改窗口大小 / 最小尺寸（见文件头第 4 条）
        host.sizingOptions = []
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        let strip = TitleDragStrip(frame: NSRect(x: 0, y: box.bounds.height - Self.dragStripHeight, width: box.bounds.width, height: Self.dragStripHeight))
        strip.autoresizingMask = [.width, .minYMargin]
        box.addSubview(strip)
        w.contentView = box
        w.setFrame(Self.restoredFrame(saved: Self.savedString(), visibleFrames: NSScreen.screens.map(\.visibleFrame),
                                      main: NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame), display: false)
        w.delegate = self
        prepare?(w)
        window = w
        return w
    }

    // MARK: 位置

    static func savedString() -> String? {
        if let s = UserDefaults.standard.string(forKey: frameKey) { return s }
        // 旧版系统存的格式：「x y 宽 高 屏幕x 屏幕y 屏幕宽 屏幕高」，取前四个
        guard let old = UserDefaults.standard.string(forKey: legacyKey) else { return nil }
        let n = old.split(separator: " ").compactMap { Double($0) }
        guard n.count >= 4 else { return nil }
        return NSStringFromRect(NSRect(x: n[0], y: n[1], width: n[2], height: n[3]))
    }

    /// 该在哪、多大打开：存过的还能在某块屏幕上抓到顶部（至少 120×20 点露在屏幕里）就用它，否则主屏中间默认大小
    static func restoredFrame(saved: String?, visibleFrames: [NSRect], main: NSRect?) -> NSRect {
        if let s = saved {
            var r = NSRectFromString(s)
            r.size.width = max(r.width, minSize.width)
            r.size.height = max(r.height, minSize.height)
            let top = NSRect(x: r.minX, y: r.maxY - dragStripHeight, width: r.width, height: dragStripHeight)
            if visibleFrames.contains(where: { let i = $0.intersection(top); return i.width >= 120 && i.height >= 20 }) { return r }
        }
        let vf = main ?? NSRect(origin: .zero, size: defaultSize)
        let size = NSSize(width: min(defaultSize.width, vf.width), height: min(defaultSize.height, vf.height))
        return NSRect(x: (vf.midX - size.width / 2).rounded(), y: (vf.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    private func save() {
        guard let w = window, !w.isMiniaturized else { return }
        UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: Self.frameKey)
    }

    func windowDidMove(_ n: Notification) { save() }
    func windowDidEndLiveResize(_ n: Notification) { save() }
    /// 双击标题缩放这类不是拖边框的改大小
    func windowDidResize(_ n: Notification) { if window?.inLiveResize == false { save() } }
    func windowWillClose(_ n: Notification) { save(); onClose() }
}
