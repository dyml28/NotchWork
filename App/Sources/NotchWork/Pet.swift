import AppKit
import Combine
import QuartzCore
import SwiftUI

extension Notification.Name {
    static let petVisibilityChanged = Notification.Name("petVisibilityChanged")
    static let petResetPosition = Notification.Name("petResetPosition")
    static let openSettings = Notification.Name("openSettings")
}

/// 从弹窗里打开客户端窗口的「设置」页（装工具在那里）
enum OpenSettings {
    @MainActor static func post() { NotificationCenter.default.post(name: .openSettings, object: nil) }
}

/// 弹窗里的工作台共用的状态
@MainActor
final class NotchModel: ObservableObject {
    @Published var focus: String? = nil
    /// 对话页签里的小分段：0 = 对话，1 = 待测
    @Published var convSub = 0
    @Published var folded: Set<String> = []
    /// 编号：0 = 对话，1 = 备忘，2 = AI 待办，3 = 进行中，4 = 一键动作，6 = 助手，7 = 工作项（5 号已停用；页签显示顺序见 PopupView：助手、AI 待办、工作项、备忘、对话、动作）
    @Published var tab = 2   // 默认打开 AI 待办；之后记住上次所选
    /// 「进行中」页签是否显示。现在隐藏：代码和读数据都留着（小龙尾尖绿珠照常数），改回 true 就恢复入口
    static let runningTabVisible = false
    /// 页签隐藏时，停在它上面的要回落到的页签（AI 待办）
    static let fallbackTab = 2
    /// 每次弹窗打开加 1，让输入框拿到光标
    @Published var focusTick = 0
    /// 点开看详情的对话、备忘（记的是它们的编号），再点一下收起
    @Published var expanded: Set<String> = []
    /// 正在弹窗里看大图的图片文件名；nil 表示没在看
    @Published var preview: String? = nil
    /// 正在弹窗里看详情的备忘（编号）；nil 表示没在看
    @Published var detail: String? = nil
    func toggleExpand(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
    var onToggle: (Bool) -> Void = { _ in }
    var onOpenClient: (String?) -> Void = { _ in }
    var onOpenNotes: () -> Void = {}
    /// 弹窗是否开着（备忘页签顶上的输入框：关弹窗时存好这条，打开时拿光标）
    @Published var panelOpen = false
    /// 让弹窗接管键盘（直接输入框要用）
    var onWantKey: () -> Void = {}
    func set(_ e: Bool) { onToggle(e) }
}

final class FirstClickHost<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class FloatPanel: NSPanel {
    /// 小龙窗口不需要键盘，点它不抢走别的 App 的输入焦点
    var keyable = true
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }
    convenience init(size: CGSize) {
        self.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
    }
}

private let fastFPS = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

// 小龙本体（画法、动作、状态）见 DragonArt.swift / Dragon.swift

// MARK: - 管理小龙和弹窗

@MainActor
final class PetController {
    static let popupSize = CGSize(width: 690, height: 720)   // 最早 440×460，先放大 30% 到 572×598，再放大 20%
    /// 在弹窗里看大图时，弹窗临时放大到这么大（屏幕放不下就缩小），收起大图后恢复
    static let previewSize = CGSize(width: 1120, height: 970)   // 最早 720×620，同比放大
    static let margin: CGFloat = 24
    /// 平时的弹窗大小：不超过当前屏幕可见区域（小屏时按屏幕缩小）
    private var fittedPopupSize: CGSize {
        let vf = petScreen.visibleFrame
        return CGSize(width: min(Self.popupSize.width, vf.width - 16), height: min(Self.popupSize.height, vf.height - 16))
    }
    /// 弹窗现在的大小：平时是 popupSize，看大图时变大
    private var size = PetController.popupSize
    private var escMonitor: Any?

    let model = NotchModel()
    private let pet: FloatPanel
    private let dragon: DragonView
    private let popup: FloatPanel
    private let wrap = NSView()
    private var open = false
    private var animID = 0
    private var monitor: Any?
    private var localMonitor: Any?
    private var bag: Set<AnyCancellable> = []
    private var lastWaiting = -1

    init(onOpenClient: @escaping (String?) -> Void, onOpenNotes: @escaping () -> Void) {
        (pet, dragon) = Self.makePetWindow()

        let m = Self.margin, S = Self.popupSize
        popup = FloatPanel(size: CGSize(width: S.width + m * 2, height: S.height + m * 2))
        popup.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: S.width + m * 2, height: S.height + m * 2))
        content.wantsLayer = true
        popup.contentView = content
        // 外层负责阴影和缩放动画，里层是圆角卡片
        wrap.frame = NSRect(x: m, y: m, width: S.width, height: S.height)
        wrap.autoresizingMask = [.width, .height]
        wrap.wantsLayer = true
        wrap.layer?.shadowColor = NSColor.black.cgColor
        wrap.layer?.shadowOpacity = 0.45
        wrap.layer?.shadowRadius = 16
        wrap.layer?.shadowOffset = CGSize(width: 0, height: -6)
        wrap.layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: S), cornerWidth: 18, cornerHeight: 18, transform: nil)
        content.addSubview(wrap)
        let card = FirstClickHost(rootView: NotchExpanded(model: model, store: Store.shared).environment(\.colorScheme, .dark))
        card.frame = NSRect(origin: .zero, size: S)
        card.autoresizingMask = [.width, .height]
        card.wantsLayer = true
        card.layer?.cornerRadius = 18
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.backgroundColor = NSColor(srgbRed: 0.07, green: 0.06, blue: 0.10, alpha: 0.97).cgColor
        card.layer?.borderColor = NSColor(srgbRed: 0.65, green: 0.55, blue: 1, alpha: 0.25).cgColor
        card.layer?.borderWidth = 1
        wrap.addSubview(card)

        model.onOpenClient = { [weak self] w in self?.setOpen(false); onOpenClient(w) }
        model.onOpenNotes = { [weak self] in self?.setOpen(false); onOpenNotes() }
        model.onToggle = { [weak self] e in self?.setOpen(e) }
        model.onWantKey = { [weak self] in self?.popup.makeKey() }
        QuoteStore.shared.model = model
        dragon.onClick = { [weak self] in guard let self else { return }; self.setOpen(!self.open) }
        dragon.onDragStart = { [weak self] in self?.setOpen(false) }
        dragon.onDragEnd = { [weak self] in self?.savePosition(); self?.updateFacing() }
        model.$tab.removeDuplicates().sink { [weak self] t in
            // 「进行中」页签隐藏了、5 号页签已移除：不管从哪来的（调试参数、旧状态），停在它们上面的都回落到 AI 待办
            if (t == 3 && !NotchModel.runningTabVisible) || t == 5 { DispatchQueue.main.async { self?.model.tab = NotchModel.fallbackTab }; return }
            if t == 2 { DispatchQueue.main.async { AITodoStore.shared.refresh() } }
            if t == 3 { DispatchQueue.main.async { RunningStore.shared.refresh() } }
            if t == 4 { DispatchQueue.main.async { ActionStore.shared.reload() } }
            if t == 0 { DispatchQueue.main.async { PendingStore.shared.reload() } }
        }.store(in: &bag)
        // 每分钟（和数据变化时）刷新待测列表，小龙头上的「超过 3 天」提示跟着变
        Store.shared.$tick.sink { _ in DispatchQueue.main.async { PendingStore.shared.reload() } }.store(in: &bag)
        PendingStore.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshInfo() }
        }.store(in: &bag)
        PendingStore.shared.reload()
        DigestEngine.shared.startScheduler()
        // 尾尖红珠子：AI 待办里「需要你」的事项条数（回复过的也算）
        AITodoStore.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.dragon.setBadge(AITodoStore.shared.badge) }
        }.store(in: &bag)
        AITodoStore.shared.start()
        RunningStore.shared.$items.map(\.count)
            .combineLatest(CodexRunning.counts(), +)
            .removeDuplicates()
            .sink { [weak self] in self?.dragon.setRunning($0) }
            .store(in: &bag)
        RunningStore.shared.start()
        model.$preview.combineLatest(model.$detail).map { $0 != nil || $1 != nil }.removeDuplicates().dropFirst().sink { [weak self] on in
            DispatchQueue.main.async { self?.previewChanged(on) }
        }.store(in: &bag)

        Store.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshInfo() }
        }.store(in: &bag)
        let nc = NotificationCenter.default
        nc.addObserver(forName: .storeChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dragon.celebrate() }
        }
        nc.addObserver(forName: .petVisibilityChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyVisibility() }
        }
        nc.addObserver(forName: .petResetPosition, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                UserDefaults.standard.removeObject(forKey: Self.originKey)
                self?.restorePosition(); self?.applyVisibility()
            }
        }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restorePosition() }
        }
        nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: pet, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.dragon.setPaused(!self.pet.occlusionState.contains(.visible)) }
        }

        restorePosition()
        refreshInfo()
        applyVisibility()

        if ProcessInfo.processInfo.environment["NOTCH_DEMO"] == "1" {
            let env = ProcessInfo.processInfo.environment
            if let t = env["NOTCH_TAB"], let n = Int(t) { model.tab = n }
            // 调试用：NOTCH_EXPAND=1 展开第一条，NOTCH_PREVIEW=1 直接看第一张备忘图，方便截图核对
            let expand = env["NOTCH_EXPAND"] == "1", preview = env["NOTCH_PREVIEW"] == "1"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.setOpen(true)
                let s = Store.shared
                if expand, self.model.tab == 2 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if let id = AITodoStore.shared.sortedItems.first?.id { self.model.expanded.insert(id) }
                    }
                }
                if expand, let id = self.model.tab == 1 ? s.notes.first?.id : s.openGroups().first?.list.first?.id { self.model.expanded.insert(id) }
                if env["NOTCH_DETAIL"] == "1", let id = s.notes.first?.id { self.model.detail = id }
                if env["NOTCH_TODO_DETAIL"] == "1" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if let id = AITodoStore.shared.sortedItems.first?.id { self.model.detail = "todo:" + id } }
                }
                if preview, let n = s.notes.first(where: { !($0.images ?? []).isEmpty })?.images?.first {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.model.preview = n }
                }
            }
        }
    }

    private func applyVisibility() {
        let show = UserDefaults.standard.object(forKey: "showPet") as? Bool ?? true
        if show { pet.orderFrontRegardless() } else { setOpen(false); pet.orderOut(nil) }
    }

    // MARK: 位置

    /// 小龙所在的窗口；拖动核对（DragTest）也用它，保证测的就是真实配置
    static func makePetWindow() -> (FloatPanel, DragonView) {
        let w = FloatPanel(size: DragonView.size)
        w.keyable = false
        // 系统不许拖这个窗口，只让小龙自己的拖动代码挪（见 DragonView.mouseDown）
        w.isMovable = false
        let v = DragonView(frame: NSRect(origin: .zero, size: DragonView.size))
        w.contentView = v
        return (w, v)
    }

    private func restorePosition() {
        if let p = Self.restoredOrigin(saved: UserDefaults.standard.string(forKey: Self.originKey),
                                       visibleFrames: NSScreen.screens.map(\.visibleFrame), main: NSScreen.main?.visibleFrame) {
            pet.setFrameOrigin(p)
        }
        updateFacing()
    }
    static let originKey = "petOrigin"
    /// 小龙该放哪：存过的位置还在某块屏幕上就用它，否则放主屏右下角
    static func restoredOrigin(saved: String?, visibleFrames: [NSRect], main: NSRect?) -> NSPoint? {
        let size = DragonView.size
        if let s = saved {
            let p = NSPointFromString(s)
            if visibleFrames.contains(where: { $0.intersects(NSRect(origin: p, size: size).insetBy(dx: 30, dy: 30)) }) { return p }
        }
        guard let vf = main else { return nil }
        return NSPoint(x: vf.maxX - size.width - 16, y: vf.minY + 16)
    }
    private func savePosition() { UserDefaults.standard.set(NSStringFromPoint(pet.frame.origin), forKey: Self.originKey) }
    private var petScreen: NSScreen {
        NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: pet.frame.midX, y: pet.frame.midY)) }) ?? NSScreen.main ?? NSScreen.screens[0]
    }
    /// 在屏幕右半边就朝左，火往屏幕里面喷
    private func updateFacing() { dragon.setFacingLeft(pet.frame.midX > petScreen.frame.midX) }

    // MARK: 收起时显示的一行字

    private func refreshInfo() {
        let s = Store.shared
        let waiting = s.open.filter { $0.waitingMe }.count
        var text = waiting > 0 ? "\(waiting) 个在等你" : (s.open.isEmpty ? "都处理完了" : "AI 在做 \(s.open.count) 个")
        // 挂了 3 天以上的：没结束的对话 + 清单里的待测行
        let overdue = s.open.filter { s.hangMinutes($0) > 4320 }.count + PendingStore.shared.items.filter { $0.convId == nil && $0.minutes > 4320 }.count
        if overdue > 0 { text += " · \(overdue) 件超过 3 天" }
        dragon.setCaption(text, alert: waiting > 0)
        if waiting != lastWaiting {
            lastWaiting = waiting
            dragon.setWaiting(waiting)
        }
    }

    // MARK: 弹窗

    private func setOpen(_ e: Bool) {
        guard e != open else { return }
        open = e
        model.panelOpen = e
        dragon.poke(opening: e)
        AITodoStore.shared.setPanelOpen(e)
        RunningStore.shared.setPanelOpen(e)
        animID += 1
        let id = animID
        if e { size = fittedPopupSize; placePopup() } else { model.preview = nil; model.detail = nil }
        let S = size, m = Self.margin
        // 从小龙所在的位置长出来
        let petInWrap = wrap.convert(popup.convertPoint(fromScreen: NSPoint(x: pet.frame.midX, y: pet.frame.midY)), from: nil)
        let a = CGPoint(x: min(max(petInWrap.x, 0), S.width), y: min(max(petInWrap.y, 0), S.height))
        guard let l = wrap.layer else { return }
        let pivot = CGPoint(x: l.anchorPoint.x * S.width, y: l.anchorPoint.y * S.height)
        let d = CGPoint(x: a.x - pivot.x, y: a.y - pivot.y)
        func scaled(_ s: CGFloat) -> CATransform3D {
            var t = CATransform3DMakeTranslation(d.x, d.y, 0)
            t = CATransform3DScale(t, s, s, 1)
            return CATransform3DTranslate(t, -d.x, -d.y, 0)
        }
        let from = l.presentation()?.transform ?? l.transform
        let fromOp = l.presentation()?.opacity ?? l.opacity
        let to = e ? CATransform3DIdentity : scaled(0.5)
        let toOp: Float = e ? 1 : 0
        if e && !popup.isVisible { l.transform = scaled(0.5); l.opacity = 0; popup.orderFrontRegardless() }
        let start = (e && fromOp == 0) ? scaled(0.5) : from

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 必须在加动画之前设：动画全部播完才调用
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.animID == id, !self.open else { return }
            self.popup.orderOut(nil)
        }
        // 短而轻：打开约 0.25 秒、只带一点点回弹，收起 0.2 秒
        let sp = CASpringAnimation(perceptualDuration: e ? 0.26 : 0.2, bounce: e ? 0.1 : 0)
        sp.keyPath = "transform"
        sp.fromValue = NSValue(caTransform3D: start); sp.toValue = NSValue(caTransform3D: to)
        sp.duration = sp.settlingDuration
        sp.preferredFrameRateRange = fastFPS
        let op = CABasicAnimation(keyPath: "opacity")
        op.fromValue = e && fromOp == 0 ? 0 : fromOp; op.toValue = toOp
        op.duration = e ? 0.15 : 0.16
        op.timingFunction = CAMediaTimingFunction(name: .easeOut)
        op.preferredFrameRateRange = fastFPS
        l.transform = to; l.opacity = toOp
        l.add(sp, forKey: "pop"); l.add(op, forKey: "fade")
        CATransaction.commit()
        _ = m

        // 打开弹窗时不抢键盘：键盘还留在你原来的 App 里。
        // 只有你点了弹窗里的输入框，弹窗才接管键盘。
        if e { watchOutside() } else { stopWatch() }
    }

    /// 放在小龙上方；上面放不下就放下方；左右不出屏幕
    private func placePopup() {
        let vf = petScreen.visibleFrame, P = pet.frame, S = size, m = Self.margin, gap: CGFloat = 4
        var x = P.midX - S.width / 2
        x = min(max(x, vf.minX + 8), vf.maxX - S.width - 8)
        let above = P.maxY + gap, below = P.minY - gap - S.height
        var y = (above + S.height <= vf.maxY - 8 || above + S.height - vf.maxY < vf.minY - below) ? above : below
        y = min(max(y, vf.minY + 8), vf.maxY - S.height - 8)
        popup.setFrame(NSRect(x: x - m, y: y - m, width: S.width + m * 2, height: S.height + m * 2), display: true)
        wrap.layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: S), cornerWidth: 18, cornerHeight: 18, transform: nil)
    }

    /// 开始 / 结束在弹窗里看大图：弹窗跟着变大 / 变回原样，看图时按 Esc 收起大图
    private func previewChanged(_ on: Bool) {
        if on {
            guard open else { return }
            let vf = petScreen.visibleFrame
            size = CGSize(width: max(fittedPopupSize.width, min(Self.previewSize.width, vf.width - 16)),
                          height: max(fittedPopupSize.height, min(Self.previewSize.height, vf.height - 16)))
            placePopup()
            // 要收到 Esc 键得让弹窗接管键盘；弹窗不会把你原来的 App 切到后台
            popup.makeKey()
            if escMonitor == nil {
                escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                    MainActor.assumeIsolated {
                        guard let self, e.keyCode == 53, e.window === self.popup, (self.model.preview != nil || self.model.detail != nil) else { return e }
                        // 悬浮引用框开着时，Esc 先收起它（输入框自己处理）
                        if QuoteStore.shared.isOpen && self.model.tab != 6 { return e }
                        // 先收大图，再收详情
                        if self.model.preview != nil { self.model.preview = nil } else { self.model.detail = nil }
                        return nil
                    }
                }
            }
        } else {
            if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
            // 弹窗还开着才缩回去；正在关的弹窗下次打开时会自己恢复大小
            guard open, size != fittedPopupSize else { return }
            size = fittedPopupSize
            placePopup()
        }
    }

    /// 点弹窗外面就收起：别的 App、桌面（全局监听），以及本应用的客户端窗口（本地监听；弹窗、小龙、右键菜单不算）
    private func watchOutside() {
        stopWatch()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.setOpen(false) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            MainActor.assumeIsolated {
                if let w = e.window, !(w is NSPanel), w.level == .normal { self?.setOpen(false) }
            }
            return e
        }
    }
    private func stopWatch() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
    }
}
