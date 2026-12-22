import AppKit
import Combine
import SwiftUI

// MARK: - 客户端窗口
//
// 1. 记住位置和尺寸：拖完、改完大小、关窗时存一次；下次（包括重启应用后）在原处、按原尺寸打开。
//    存的位置已经不在任何一块屏幕上（比如拔了外接屏），就回到主屏中间的默认大小。
// 2. 窗口已经开着（被挡住或最小化了）再点「打开客户端」：只把它叫到前面，不新建、不挪位置。
// 3. 拖动：用系统标准标题栏（红绿灯那一行，透明、和窗口同色），拖动、双击缩放全走系统自己的标题栏。
//    以前界面铺满整个窗口、盖住标题栏，拖窗口要经过界面或自己加的拖动条再转给系统，
//    系统日志里每次拖完都报「窗口移动没开始就结束了」，应用和系统对窗口在哪对不上。现在不再盖一层。
// 4. 窗口大小只由这里管：界面（SwiftUI）不再自动改窗口的大小和最小尺寸，拖动中途不会被它改位置。
// 5. 跨屏拖动（拖动记录查实的原因）：系统会记住窗口在每块屏上最后待过的位置。拖着窗口一换屏，
//    系统自己（NSWindow 的 NSScreenLayout 部分）就调一次 setFrame，把窗口摆回它上次在这块屏上的位置；
//    系统拖动随后按「鼠标 + 新位置」接着拖，于是每换一次屏，窗口相对鼠标就整体错开一段
//    （12-17 10:09 那次：错开 +661,+50，回到原屏又变 +611,−102，每次都正好等于「上次在这块屏的位置 − 当时的位置」）。
//    换屏那一下系统其实调两次（都走 setFrame(_:display:animate:)）：先按它自己算的「挪到新屏」摆一次，再按屏幕记忆摆一次。
//    现在按着标题栏拖的时候，大小不变、只换位置的改动一律挡掉；松手后把应用记的位置对齐到系统实际位置，
//    对齐时系统又会按屏幕记忆摆一次，所以对齐后半秒内也挡。拉边框、双击缩放（会改大小）照常。
//    无界面对照（用 WindowServer 接口在两块屏之间来回挪 318 步，和系统拖动一样不经过应用）：
//    不挡时每换一次屏错开 40~1800 点，挡了以后 0 步错开，松手后应用记的位置和屏幕都对。
// 6. 拖动记录：每次按住标题栏拖，把鼠标、系统实际摆的窗口位置、应用以为的窗口位置每秒 30 次记进
//    ~/Library/Logs/个人工作台/客户端窗口拖动.log（系统日志会把内容打码，看不到数）。还飘时看这份。

/// 客户端窗口本身：按住标题栏拖的过程中，挡掉系统换屏时自己摆的位置（见文件头第 5 条）；
/// 拖动记录开着时，谁改了窗口位置都记一笔
final class ClientNSWindow: NSWindow {
    weak var chatBar: NSView?
    weak var chatHistory: NSView?

    // 先按实际窗口坐标判断，再让原事件继续派发，外部按钮第一次点击就生效。
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            collapseChatIfOutside(event.locationInWindow)
        }
        super.sendEvent(event)
    }

    func collapseChatIfOutside(_ point: NSPoint) {
        guard QuoteStore.client.expanded else { return }
        for view in [chatBar, chatHistory].compactMap({ $0 }) where view.window === self {
            if view.convert(view.bounds, to: nil).contains(point) { return }
        }
        QuoteStore.client.expanded = false
    }

    /// 鼠标左键是不是按着；核对时替换
    static var buttonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// 这次按下是不是按在标题栏上（客户端窗口控制器在按下时调 titleDown）
    var titlePressed = false
    /// 不看「是不是在拉边框」：系统换屏摆位置时，自己也标成了在调整大小（实测）；拉边框会改大小，下面按大小区分
    var titleDragging: Bool { titlePressed && Self.buttonDown() }
    weak var tracer: DragTracer?
    /// 松手对齐之后的那一小会儿：只认这个位置
    private var holdOrigin: NSPoint?
    private var holdUntil = Date.distantPast
    private var watch: Timer?
    /// 松手对齐后调（控制器拿来存位置）
    var onSynced: () -> Void = {}

    /// 按在标题栏上：开始挡；松手时把应用记的位置对齐到系统实际摆的位置
    func titleDown() {
        titlePressed = true
        watch?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !Self.buttonDown() else { return }
                self.watch?.invalidate(); self.watch = nil
                self.titlePressed = false
                self.syncToServer()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        watch = t
    }

    /// 拖动中挡掉了系统的摆放，应用记的位置可能还停在旧处；松手后按系统实际位置改回来。
    /// 改的时候系统又会按屏幕记忆摆一次，所以接下来半秒内只认这个位置
    func syncToServer() {
        guard let ws = DragTracer.serverOrigin(self) else { return }
        holdOrigin = ws; holdUntil = Date().addingTimeInterval(0.5)
        tracer?.note("松手对齐：应用记的 \(DragTracer.r(frame)) → 系统实际 \(Int(ws.x)),\(Int(ws.y))")
        if ws != frame.origin { super.setFrame(NSRect(origin: ws, size: frame.size), display: true) }
        onSynced()
    }

    /// 拖着标题栏时（以及松手对齐后的半秒），大小不变、只换位置的改动都不是主人要的（拖动由系统自己挪，不经过这里），挡掉
    private func blocked(_ r: NSRect, _ how: String) -> Bool {
        guard r.size == frame.size, r.origin != frame.origin else { return false }
        guard titleDragging || (Date() < holdUntil && r.origin != holdOrigin) else { return false }
        tracer?.note("挡掉 \(how) \(DragTracer.r(r))（拖动中只改位置）", stack: true)
        return true
    }
    override func setFrame(_ r: NSRect, display: Bool) {
        if blocked(r, "setFrame") { return }
        tracer?.note("setFrame \(DragTracer.r(r))", stack: true); super.setFrame(r, display: display)
    }
    // 换屏时系统走这一个：先按它自己算的「挪到新屏」摆一次，再按「上次在这块屏的位置」摆一次（实测两次都是只改位置）
    override func setFrame(_ r: NSRect, display: Bool, animate: Bool) {
        if blocked(r, "setFrame(animate)") { return }
        super.setFrame(r, display: display, animate: animate)
    }
    override func setFrameTopLeftPoint(_ p: NSPoint) {
        if blocked(NSRect(x: p.x, y: p.y - frame.height, width: frame.width, height: frame.height), "setFrameTopLeftPoint") { return }
        super.setFrameTopLeftPoint(p)
    }
    override func setFrameOrigin(_ p: NSPoint) {
        if blocked(NSRect(origin: p, size: frame.size), "setFrameOrigin") { return }
        tracer?.note("setFrameOrigin \(Int(p.x)),\(Int(p.y))", stack: true); super.setFrameOrigin(p)
    }
}

/// 拖动记录（见文件头第 6 条）：按下标题栏开始，松开鼠标结束，结束时写一行汇总
@MainActor
final class DragTracer {
    static var file = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/个人工作台/客户端窗口拖动.log")
    static func r(_ r: NSRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
    private weak var window: NSWindow?
    private var timer: Timer?
    private var t0 = Date()
    private var start: (mouse: NSPoint, ws: NSPoint, ak: NSPoint)?
    private var lines: [String] = []
    private var maxWS: CGFloat = 0, maxAK: CGFloat = 0, sets = 0, willMove = false
    private var screens: [String] = []
    var active: Bool { timer != nil }

    init(window: NSWindow) { self.window = window }

    /// 系统实际摆的窗口位置（换成和应用一样的左下角坐标）
    static func serverOrigin(_ w: NSWindow) -> NSPoint? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(w.windowNumber)) as? [[String: Any]],
              let b = list.first?[kCGWindowBounds as String] as? [String: CGFloat],
              let x = b["X"], let y = b["Y"], let h = b["Height"] else { return nil }
        let H = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: x, y: H - y - h)
    }

    func begin() {
        guard let w = window, timer == nil else { return }
        t0 = Date(); lines = []; maxWS = 0; maxAK = 0; sets = 0; willMove = false; screens = []
        let m = NSEvent.mouseLocation
        start = (m, Self.serverOrigin(w) ?? w.frame.origin, w.frame.origin)
        note("按下标题栏：窗口 \(Self.r(w.frame))，鼠标 \(Int(m.x)),\(Int(m.y))，屏幕 \(Self.screenName(m))；各屏 " +
             NSScreen.screens.map { "\($0.localizedName) \(Self.r($0.frame)) 可用 \(Self.r($0.visibleFrame)) 缩放 \($0.backingScaleFactor)" }.joined(separator: "；"))
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    static func screenName(_ p: NSPoint) -> String { NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }?.localizedName ?? "屏幕外" }

    func note(_ s: String, stack: Bool = false) {
        guard active || s.hasPrefix("按下") else { return }
        if s.hasPrefix("set") { sets += 1 }
        var line = String(format: "%5.0fms ", Date().timeIntervalSince(t0) * 1000) + s
        if stack {
            line += "  ← " + Thread.callStackSymbols.dropFirst(2).prefix(4).map { l -> String in
                let p = l.split(separator: " ", omittingEmptySubsequences: true); return p.count > 3 ? String(p[3]) : "" }.joined(separator: " < ")
        }
        lines.append(line)
    }
    func event(_ name: String) {
        guard active, let w = window else { return }
        if name == "willMove" { willMove = true }
        note("\(name)：应用记的窗口 \(Self.r(w.frame))，屏幕 \(w.screen?.localizedName ?? "?")")
    }

    private func sample() {
        guard let w = window, let s = start else { return }
        let m = NSEvent.mouseLocation
        let ws = Self.serverOrigin(w) ?? .zero, ak = w.frame.origin
        let dm = NSPoint(x: m.x - s.mouse.x, y: m.y - s.mouse.y)
        let offWS = NSPoint(x: ws.x - s.ws.x - dm.x, y: ws.y - s.ws.y - dm.y)
        let offAK = NSPoint(x: ak.x - s.ak.x - dm.x, y: ak.y - s.ak.y - dm.y)
        maxWS = max(maxWS, hypot(offWS.x, offWS.y)); maxAK = max(maxAK, hypot(offAK.x, offAK.y))
        let sc = Self.screenName(m)
        if screens.last != sc { screens.append(sc) }
        note(String(format: "鼠标 %.0f,%.0f [%@] 系统窗口 %.0f,%.0f 错开 %+.0f,%+.0f | 应用记的 %.0f,%.0f 错开 %+.0f,%+.0f",
                    m.x, m.y, sc, ws.x, ws.y, offWS.x, offWS.y, ak.x, ak.y, offAK.x, offAK.y))
        if !ClientNSWindow.buttonDown() { end() }
    }

    private func end() {
        timer?.invalidate(); timer = nil
        lines.append(String(format: "汇总：拖了 %.1f 秒，经过 %@；系统实际窗口和鼠标最多错开 %.0f 点，应用记的位置最多错开 %.0f 点；收到「开始拖」%@；应用侧改窗口 %d 次",
                            Date().timeIntervalSince(t0), screens.joined(separator: "→"), maxWS, maxAK, willMove ? "是" : "否", sets))
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = "==== \(df.string(from: t0)) ====\n" + lines.joined(separator: "\n") + "\n\n"
        let fm = FileManager.default, dir = (Self.file as NSString).deletingLastPathComponent
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 超过 2MB 就从头写，只留最近的
        if let a = try? fm.attributesOfItem(atPath: Self.file), (a[.size] as? Int ?? 0) > 2_000_000 { try? fm.removeItem(atPath: Self.file) }
        if let h = FileHandle(forWritingAtPath: Self.file) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(toFile: Self.file, atomically: true, encoding: .utf8) }
        lines = []
    }
}

@MainActor
final class ClientWindowController: NSObject, NSWindowDelegate {
    static let frameKey = "clientWindowFrame"
    /// 以前用系统自动存的位置（setFrameAutosaveName），第一次升级时从这里接过来
    static let legacyKey = "NSWindow Frame ClientWindow"
    /// 默认大小、最小尺寸跟着设置里的「字体大小」放大（数字是「标准」档）
    static var defaultSize: NSSize { NSSize(width: cz(1000), height: cz(660)) }
    /// 按比例算出的最小尺寸（不看屏幕）
    static var idealMinSize: NSSize { NSSize(width: cz(860), height: cz(560)) }
    /// 实际用的最小尺寸：按比例放大，但不超过屏幕可见区域（减去标题栏），超了就封顶，内容靠滚动
    static func minSize(screen: NSRect?) -> NSSize {
        let m = idealMinSize
        guard let vf = screen else { return m }
        return NSSize(width: min(m.width, vf.width.rounded(.down)), height: min(m.height, (vf.height - dragStripHeight).rounded(.down)))
    }
    static var minSize: NSSize { minSize(screen: NSScreen.main?.visibleFrame) }
    /// 判断「顶部还能抓到」用的标题栏高度
    static var dragStripHeight: CGFloat {
        let content = NSRect(x: 0, y: 0, width: 860, height: 560)
        return NSWindow.frameRect(forContentRect: content, styleMask: windowStyle).height - content.height
    }
    private static let windowStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]

    private(set) var window: NSWindow?
    /// 核对用：换成会记下「谁改了窗口位置」的窗口
    static var windowClass: NSWindow.Type = ClientNSWindow.self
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
        let w = Self.windowClass.init(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                         styleMask: Self.windowStyle, backing: .buffered, defer: false)
        w.title = appName
        // 系统标准标题栏：透明、和窗口同色、不显示标题文字（应用名写在左侧菜单顶上）；界面从标题栏下面开始，不盖住它
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = false
        let host = NSHostingView(rootView: makeRoot())
        // 界面不自动改窗口大小 / 最小尺寸（见文件头第 4 条）
        host.sizingOptions = []
        // 界面放在一个普通容器里：界面直接当窗口内容时会自己去改窗口最小尺寸
        let box = NSView(frame: NSRect(origin: .zero, size: Self.defaultSize))
        host.frame = box.bounds
        host.autoresizingMask = [.width, .height]
        box.addSubview(host)
        w.contentView = box
        w.contentMinSize = Self.minSize
        w.setFrame(Self.restoredFrame(saved: Self.savedString(), visibleFrames: NSScreen.screens.map(\.visibleFrame),
                                      main: NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame), display: false)
        w.delegate = self
        // 设置里「字体大小」松手定下后：最小尺寸跟着变
        scaleSub = ClientZoom.shared.$committed.dropFirst().removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.applyScale() }
        }
        prepare?(w)
        window = w
        startTrace(w)
        return w
    }

    private var scaleSub: AnyCancellable?
    /// 改了「字体大小」：最小尺寸跟着变；窗口比新的最小尺寸小就放大到刚好够（左上角不动，不超出所在屏幕）
    func applyScale() {
        guard let w = window else { return }
        let min = Self.minSize(screen: (w.screen ?? NSScreen.main)?.visibleFrame)
        w.contentMinSize = min
        let cur = w.contentRect(forFrameRect: w.frame).size
        guard cur.width < min.width || cur.height < min.height else { return }
        var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: max(cur.width, min.width), height: max(cur.height, min.height))))
        f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)
        if let vf = w.screen?.visibleFrame {
            if f.maxX > vf.maxX { f.origin.x = max(vf.minX, vf.maxX - f.width) }
            if f.minY < vf.minY { f.origin.y = vf.minY }
        }
        w.setFrame(f, display: true)
        save()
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

    func windowDidMove(_ n: Notification) { tracer?.event("didMove"); save() }
    func windowWillMove(_ n: Notification) { tracer?.event("willMove") }
    func windowDidChangeScreen(_ n: Notification) { tracer?.event("换屏"); save() }

    // MARK: 拖动记录（见文件头第 6 条）
    private(set) var tracer: DragTracer?
    private var downMonitor: Any?
    private func startTrace(_ w: NSWindow) {
        let t = DragTracer(window: w)
        tracer = t
        (w as? ClientNSWindow)?.tracer = t
        (w as? ClientNSWindow)?.onSynced = { [weak self] in self?.save() }
        // 在标题栏（界面上面那一行）按下才开始记；只看不改，事件照常往下走
        downMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak w, weak t] e in
            MainActor.assumeIsolated {
                guard let w, e.window === w else { return }
                let onTitle = e.locationInWindow.y > w.contentLayoutRect.maxY
                if onTitle { (w as? ClientNSWindow)?.titleDown() } else { (w as? ClientNSWindow)?.titlePressed = false }
                if onTitle { t?.begin() }
            }
            return e
        }
    }
    func windowDidEndLiveResize(_ n: Notification) { save() }
    /// 双击标题缩放这类不是拖边框的改大小
    func windowDidResize(_ n: Notification) { if window?.inLiveResize == false { save() } }
    func windowWillClose(_ n: Notification) { save(); onClose() }
}
