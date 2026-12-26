import AppKit
import QuartzCore

/// 小龙此刻的样子。前五个是「一直保持」的，后面是一闪而过的
enum DragonState: String, CaseIterable {
    case idle      // 待机：呼吸、眨眼、尾巴轻摆
    case alert     // 有事等主人：抬头张望、举爪、冒 ! 气泡
    case busy      // AI 在跑：敲键盘、头顶转圈思考
    case sleep     // 长时间没动静：打盹冒 zzz
    case cheer     // 刚完成一件事：蹦跳、迸星星、喷小火
    case poke      // 点开面板：小回应
    case drag      // 被拎着拖动：扑翅膀挣扎
}

private enum Prop { case tx, ty, rot, sx, sy, op }

private struct Track {
    let layer: CALayer
    let prop: Prop
    let values: [CGFloat]      // ty 向下为正，rot 顺时针为正（度）
    var times: [Double]? = nil
    let dur: Double
    var loop = true
    var delay: Double = 0
    var linear = false
}

/// 一条紫色小龙（朝右画，靠屏幕右半边时整体镜像朝左）。
/// 每个部件是一张预先画好的高清小图；动作全是 Core Animation 的关键帧动画，由系统渲染进程播放，
/// App 自己不用每帧计算。空闲时只用很低的帧率，没动静（被挡住、打盹）时更低甚至暂停。
final class DragonView: NSView {
    static let size = CGSize(width: DragonArt.W, height: DragonArt.H)
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 窗口只由下面的拖动代码挪。默认透明视图会让系统也去拖窗口，两边同时挪就会来回闪，松手后还被系统挪回去
    override var mouseDownCanMoveWindow: Bool { false }

    var onClick: () -> Void = {}
    var onDragEnd: () -> Void = {}
    var onDragStart: () -> Void = {}

    // 帧率：待机很低，有事时中等，蹦跳/被拖时高
    private static let lowFPS = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
    private static let midFPS = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
    private static let highFPS = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)

    // 图层
    private let stage = CALayer()
    private let shadowL = CALayer()
    private let rig = CALayer()
    private var tailL = CALayer(), wingL = CALayer(), footB = CALayer(), bodyL = CALayer(), footF = CALayer()
    private var keyboardL = CALayer(), armFar = CALayer(), armNear = CALayer()
    private let headG = CALayer()
    private let face = CALayer()
    private var whites = CALayer(), pupils = CALayer(), pupA = CALayer(), pupB = CALayer(), lids = CALayer(), happy = CALayer()
    private var tongueL = CALayer()
    private var browA = CALayer(), browB = CALayer()
    private let mouthL = CALayer()
    private let fire = CAEmitterLayer()
    private var mouths: [String: CGImage] = [:]
    // 特效
    private let bubbleH = CALayer(), orbitH = CALayer(), orbitG = CALayer(), sweatL = CALayer()
    private var zs: [CALayer] = [], stars: [CALayer] = []
    // 文字标签（不跟着镜像）
    private let caption = CATextLayer(), captionBg = CALayer()
    // 尾尖垂下的一串数字珠：tipRig / tipTail 是身子和尾巴的「影子层」，和它们做一模一样的动作，
    // 但放在最上层，所以整串粘着尾尖走、又不会被身子挡住。tipHolder 把尾巴的转动抵消掉（绳子保持往下垂），
    // swingL 再晚一点点跟着尾巴摆一小下，做出坠子的惯性晃动
    private let tipRig = CALayer(), tipTail = CALayer(), tipHolder = CALayer(), swingL = CALayer(), cordL = CALayer()
    private let redBead = CALayer(), redFace = CALayer(), redGlow = CALayer()
    private let greenBead = CALayer(), greenFace = CALayer(), greenGlow = CALayer()
    private var redText = "", greenText = ""
    private var chromeOn = true
    private var cordLen: CGFloat = 0
    private var beadOverride: (Int, Int)? = nil   // 核对用：只改显示的数字，不影响小龙状态
    /// 整只龙在画面里往「头」那一侧挪一点，给尾尖的珠子留出位置
    static let shiftX: CGFloat = 10

    // 输入
    private var downAt: NSPoint = .zero
    private var dragging = false { didSet { if dragging != oldValue { resolve() } } }
    private var hovering = false
    private var look = CGPoint.zero            // 鼠标相对眼睛的方向，-1...1
    private var waiting = 0, badgeN = 0, runningN = 0
    private var asleep = false
    private var oneShot: DragonState? = nil
    private var oneShotWork: DispatchWorkItem?
    private var sleepWork: DispatchWorkItem?
    private var extraWork: DispatchWorkItem?
    private var shownKey = ""
    private var area: NSTrackingArea?
    private var facingLeft = false

    // 离屏渲染（核对用）：不真的播动画，只记下动作表，需要时按时间采样
    private(set) var offscreen = false
    private var current: [Track] = []
    private var animated: [CALayer] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        build()
    }
    convenience init(offscreen: Bool) {
        self.init(frame: NSRect(origin: .zero, size: Self.size))
        self.offscreen = offscreen
        if offscreen { resolve(force: true) }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 搭建

    private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: DragonArt.H - (y + DragonArt.oy)) }
    private func group(pivot: CGPoint) -> CALayer {
        let g = CALayer()
        g.bounds = CGRect(x: 0, y: 0, width: DragonArt.W, height: DragonArt.H)
        g.anchorPoint = CGPoint(x: pivot.x / DragonArt.W, y: 1 - (pivot.y + DragonArt.oy) / DragonArt.H)
        g.position = pt(pivot.x, pivot.y)
        return g
    }
    private func part(_ rect: CGRect, pivot: CGPoint? = nil, _ draw: (CGContext) -> Void) -> CALayer {
        let l = CALayer()
        l.bounds = CGRect(origin: .zero, size: rect.size)
        let pv = pivot ?? CGPoint(x: rect.midX, y: rect.midY)
        l.anchorPoint = CGPoint(x: (pv.x - rect.minX) / rect.width, y: 1 - (pv.y - rect.minY) / rect.height)
        l.position = pt(pv.x, pv.y)
        l.contents = DragonArt.img(rect, draw)
        l.contentsGravity = .resize
        l.minificationFilter = .trilinear
        l.magnificationFilter = .linear
        return l
    }

    private func build() {
        guard let root = layer else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let bounds = CGRect(origin: .zero, size: Self.size)
        stage.bounds = bounds; stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        root.addSublayer(stage)

        let A = DragonArt.self
        // 地面影子
        let sr = CGRect(x: 10, y: 106, width: 122, height: 16)
        shadowL.contents = A.img(sr) { A.shadow($0, sr) }
        shadowL.bounds = CGRect(origin: .zero, size: sr.size); shadowL.position = pt(sr.midX, sr.midY)
        stage.addSublayer(shadowL)

        let rigPivot = CGPoint(x: 66, y: 111)
        let g = group(pivot: rigPivot)
        rig.bounds = g.bounds; rig.anchorPoint = g.anchorPoint; rig.position = g.position
        stage.addSublayer(rig)

        tailL = part(A.tailRect, pivot: A.tailPivot, A.tail)
        wingL = part(A.wingRect, pivot: A.wingPivot, A.wing)
        footB = part(A.footRect(back: true), pivot: A.footPivot(back: true)) { A.foot($0, back: true) }
        bodyL = part(A.bodyRect, pivot: A.bodyPivot, A.body)
        footF = part(A.footRect(back: false), pivot: A.footPivot(back: false)) { A.foot($0, back: false) }
        keyboardL = part(A.keyboardRect, A.keyboard)
        armFar = part(A.armRect(far: true), pivot: A.armPivot(far: true)) { A.arm($0, far: true) }
        armNear = part(A.armRect(far: false), pivot: A.armPivot(far: false)) { A.arm($0, far: false) }
        [tailL, wingL, footB, bodyL, footF, keyboardL, armFar, armNear].forEach { rig.addSublayer($0) }   // 远处那只手藏在身体后面，只在举手时露出来
        keyboardL.opacity = 0

        // 头：绕脖子转，脸（眼睛眉毛）可以整体微微平移，做「转头看鼠标」
        let hg = group(pivot: A.headPivot)
        headG.bounds = hg.bounds; headG.anchorPoint = hg.anchorPoint; headG.position = hg.position
        rig.addSublayer(headG)
        headG.addSublayer(part(A.headRect, pivot: A.headPivot, A.head))
        face.bounds = hg.bounds; face.anchorPoint = CGPoint(x: 0.5, y: 0.5); face.position = CGPoint(x: DragonArt.W / 2, y: DragonArt.H / 2)
        headG.addSublayer(face)
        whites = part(A.eyesRect, A.eyeWhites)
        // 两颗黑眼珠各是一层（可以各转各的），外面再包一层（一起盯鼠标）
        pupils.bounds = hg.bounds; pupils.anchorPoint = CGPoint(x: 0.5, y: 0.5); pupils.position = CGPoint(x: DragonArt.W / 2, y: DragonArt.H / 2)
        pupA = part(A.pupilRect(near: true)) { A.pupil($0, near: true) }
        pupB = part(A.pupilRect(near: false)) { A.pupil($0, near: false) }
        pupils.addSublayer(pupB); pupils.addSublayer(pupA)
        lids = part(A.lidRect, pivot: CGPoint(x: A.lidRect.midX, y: A.lidRect.minY + 1), A.lids)
        happy = part(A.eyesRect, A.happyEyes)
        let browRect = CGRect(x: 0, y: 0, width: 14, height: 5)
        let bImg = A.img(browRect) { A.brow($0, near: true) }
        func mkBrow(_ cx: CGFloat, _ cy: CGFloat) -> CALayer {
            let l = CALayer(); l.bounds = CGRect(origin: .zero, size: browRect.size); l.contents = bImg; l.contentsGravity = .resize
            l.position = pt(cx, cy); l.opacity = 0; return l
        }
        browA = mkBrow(64, 23); browB = mkBrow(96.5, 21.5)
        [whites, pupils, lids, happy, browA, browB].forEach { face.addSublayer($0) }
        lids.transform = CATransform3DMakeScale(1, 0.001, 1)
        happy.isHidden = true
        for k in ["smile", "grin", "talk", "flat", "sleep", "wobble"] { mouths[k] = A.img(A.mouthRect) { A.mouth($0, k) } }
        mouthL.bounds = CGRect(origin: .zero, size: A.mouthRect.size); mouthL.position = pt(A.mouthRect.midX, A.mouthRect.midY)
        mouthL.contents = mouths["smile"]; mouthL.contentsGravity = .resize
        headG.addSublayer(mouthL)
        tongueL = part(A.tongueRect, pivot: A.tonguePivot, A.tongue)
        headG.addSublayer(tongueL)

        // 火焰：从嘴前面往外喷一小口
        fire.frame = bounds
        fire.emitterPosition = pt(104, 76)
        fire.emitterShape = .point
        fire.renderMode = .additive
        fire.birthRate = 0
        let cell = CAEmitterCell()
        cell.contents = Self.flameDot(scale: scale)
        cell.birthRate = 90
        cell.lifetime = 0.45; cell.lifetimeRange = 0.12
        cell.velocity = 70; cell.velocityRange = 20
        cell.emissionLongitude = 0; cell.emissionRange = 0.3
        cell.yAcceleration = 36
        cell.scale = 0.22; cell.scaleRange = 0.06; cell.scaleSpeed = 0.5
        cell.alphaSpeed = -2.0
        cell.color = NSColor(srgbRed: 1, green: 0.58, blue: 0.2, alpha: 1).cgColor
        cell.greenRange = 0.25; cell.blueRange = 0.1
        fire.emitterCells = [cell]
        headG.addSublayer(fire)

        // 特效：气泡、转圈的思考点、zzz、星星、汗滴。都先藏起来，各状态自己放出来
        let br = CGRect(x: 0, y: 0, width: 26, height: 28)
        bubbleH.bounds = CGRect(origin: .zero, size: br.size); bubbleH.position = pt(122, 25)
        bubbleH.contents = A.img(br) { A.bubble($0, br) }; bubbleH.contentsGravity = .resize; bubbleH.opacity = 0
        bubbleH.anchorPoint = CGPoint(x: 0.2, y: 0)
        stage.addSublayer(bubbleH)
        orbitG.bounds = CGRect(x: 0, y: 0, width: 28, height: 28); orbitG.position = pt(30, 6); orbitG.opacity = 0
        for (i, col) in [0xFFE38A, 0xFFB5D6, 0xA5E8FF].enumerated() {
            let r = CGRect(x: 0, y: 0, width: 7 - CGFloat(i), height: 7 - CGFloat(i))
            let d = CALayer(); d.bounds = CGRect(origin: .zero, size: r.size); d.contents = A.img(r) { A.orbitDot($0, r, UInt32(col)) }
            let ang = CGFloat(i) * 2 * .pi / 3
            d.position = CGPoint(x: 14 + cos(ang) * 11, y: 14 + sin(ang) * 11)
            orbitG.addSublayer(d)
        }
        stage.addSublayer(orbitG)
        for sz in [11, 14, 18] as [CGFloat] {
            let r = CGRect(x: 0, y: 0, width: sz, height: sz)
            let z = CALayer(); z.bounds = CGRect(origin: .zero, size: r.size); z.contents = A.img(r) { A.zGlyph($0, r) }; z.contentsGravity = .resize
            z.position = pt(118, 22); z.opacity = 0
            stage.addSublayer(z); zs.append(z)
        }
        for (i, col) in [0xFFE066, 0xFFFFFF, 0xFFB5D6, 0xA5E8FF].enumerated() {
            let sz: CGFloat = i == 1 ? 8 : 11
            let r = CGRect(x: 0, y: 0, width: sz, height: sz)
            let s = CALayer(); s.bounds = CGRect(origin: .zero, size: r.size); s.contents = A.img(r) { A.star($0, r, UInt32(col)) }; s.contentsGravity = .resize
            s.position = pt(80, 12); s.opacity = 0
            stage.addSublayer(s); stars.append(s)
        }
        let sw = CGRect(x: 0, y: 0, width: 9, height: 12)
        sweatL.bounds = CGRect(origin: .zero, size: sw.size); sweatL.contents = A.img(sw) { A.sweat($0, sw) }; sweatL.contentsGravity = .resize
        sweatL.position = pt(117, 19); sweatL.opacity = 0
        stage.addSublayer(sweatL)

        // 底下一行字、两个数字角标（不跟着镜像）
        captionBg.cornerRadius = 9
        captionBg.backgroundColor = NSColor(white: 0.08, alpha: 0.85).cgColor
        captionBg.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        captionBg.borderWidth = 0.5
        caption.fontSize = 11
        caption.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        caption.alignmentMode = .center
        caption.contentsScale = scale
        root.addSublayer(captionBg); root.addSublayer(caption)

        // 尾尖数字珠（放在最上层）
        let tg = group(pivot: rigPivot)
        tipRig.bounds = tg.bounds; tipRig.anchorPoint = tg.anchorPoint; tipRig.position = tg.position
        tipTail.bounds = tailL.bounds; tipTail.anchorPoint = tailL.anchorPoint; tipTail.position = tailL.position
        tipHolder.bounds = .zero
        tipHolder.position = CGPoint(x: A.tailTip.x - A.tailRect.minX, y: A.tailRect.maxY - A.tailTip.y)
        swingL.bounds = .zero; swingL.position = .zero
        cordL.anchorPoint = CGPoint(x: 0.5, y: 1); cordL.position = .zero; cordL.contentsGravity = .resize; cordL.isHidden = true
        swingL.addSublayer(cordL)
        for (bead, face, glow) in [(redBead, redFace, redGlow), (greenBead, greenFace, greenGlow)] {
            face.contentsGravity = .resize; face.contentsScale = 3
            glow.opacity = 0; glow.contentsGravity = .resize
            bead.addSublayer(glow); bead.addSublayer(face); bead.isHidden = true
            swingL.addSublayer(bead)
        }
        tipHolder.addSublayer(swingL)
        tipTail.addSublayer(tipHolder); tipRig.addSublayer(tipTail); stage.addSublayer(tipRig)

        animated = [shadowL, rig, tailL, wingL, footB, bodyL, footF, keyboardL, armFar, armNear, headG, face, pupils, pupA, pupB, lids, mouthL, tongueL,
                    bubbleH, orbitG, sweatL, tipRig, tipTail, tipHolder, swingL] + zs + stars
        resolve(force: true)
    }

    /// 火焰粒子：一个带柔边的小圆点
    private static func flameDot(scale: CGFloat) -> CGImage? {
        let s = Int(24 * scale)
        guard let ctx = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
        let c = CGPoint(x: CGFloat(s) / 2, y: CGFloat(s) / 2)
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(s) / 2, options: [])
        return ctx.makeImage()
    }

    // MARK: 外部信号

    /// AI 待办里「需要你」的事项条数（尾尖的红灯笼，回复过但对方还没处理的也算）
    func setBadge(_ n: Int) {
        let old = badgeN
        badgeN = max(n, 0)
        refreshBeads()
        react(redBead, glow: redGlow, old: old, new: badgeN)
        activity(); resolve()
    }

    /// 此刻正在跑的 AI 会话数（尾尖的绿龙珠）。数量减少说明有一个跑完了，小龙庆祝一下
    func setRunning(_ n: Int) {
        let finished = n < runningN
        let old = runningN
        runningN = max(n, 0)
        refreshBeads()
        react(greenBead, glow: greenGlow, old: old, new: runningN)
        activity()
        if finished { celebrate() } else { resolve() }
    }

    /// 重画数字、穿珠子：绳子从尾尖往下垂，红珠在上、绿珠在下一前一后穿在绳上，末端一个结加穗子；只有一种就只穿那一颗
    private func refreshBeads() {
        let A = DragonArt.self
        CATransaction.begin(); CATransaction.setDisableActions(true)
        func fill(_ bead: CALayer, _ face: CALayer, _ glow: CALayer, _ b: DragonArt.Bead, _ color: UInt32) {
            bead.bounds = CGRect(origin: .zero, size: b.size)
            bead.anchorPoint = CGPoint(x: b.center.x / b.size.width, y: 1 - b.center.y / b.size.height)
            face.frame = bead.bounds; face.contents = b.image
            let gs = max(b.size.width, b.size.height) + 14
            glow.bounds = CGRect(x: 0, y: 0, width: gs, height: gs)
            glow.position = CGPoint(x: b.center.x, y: b.size.height - b.center.y)
            glow.contents = A.glow(CGRect(x: 0, y: 0, width: gs, height: gs), color)
        }
        let rn = beadOverride?.0 ?? badgeN, gn = beadOverride?.1 ?? runningN
        let rt = rn > 0 ? A.countText(rn) : "", gt = gn > 0 ? A.countText(gn) : ""
        if rt != redText { redText = rt; if !rt.isEmpty { fill(redBead, redFace, redGlow, A.redBead(rt), 0xFFB347) } }
        if gt != greenText { greenText = gt; if !gt.isEmpty { fill(greenBead, greenFace, greenGlow, A.greenBead(gt), 0x9CFFC4) } }
        let showR = !rt.isEmpty && chromeOn, showG = !gt.isEmpty && chromeOn
        redBead.isHidden = !showR; greenBead.isHidden = !showG
        // 位置以绳子系在尾尖的那一点为原点（向上为正），往下一颗接一颗
        var y: CGFloat = -5
        if showR { let h = redBead.bounds.height - 4; redBead.position = CGPoint(x: 0, y: y - h / 2); y -= h + 3 }
        if showG { let h = greenBead.bounds.height - 4; greenBead.position = CGPoint(x: 0, y: y - h / 2); y -= h + 1 }
        cordL.isHidden = !(showR || showG)
        if showR || showG {
            let L = -y
            if L != cordLen { cordLen = L; let (im, sz) = A.cord(length: L); cordL.contents = im; cordL.bounds = CGRect(origin: .zero, size: sz) }
        }
        CATransaction.commit()
    }

    /// 数量变化时的小反应：刚冒出来时弹出来并闪一下光，变多时弹一下，变少时缩一下。只做一次，不循环
    private func react(_ bead: CALayer, glow: CALayer, old: Int, new: Int) {
        guard !offscreen, new != old, new > 0, chromeOn else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        if old == 0 { a.values = [0.2, 1.3, 0.88, 1.06, 1] } else if new > old { a.values = [1, 1.3, 0.9, 1.05, 1] } else { a.values = [1, 0.82, 1.06, 1] }
        a.keyTimes = (a.values!.count == 5 ? [0, 0.35, 0.6, 0.8, 1] : [0, 0.4, 0.75, 1]) as [NSNumber]
        a.duration = 0.5
        a.preferredFrameRateRange = Self.highFPS
        bead.add(a, forKey: "pop")
        if new > old {
            let g = CAKeyframeAnimation(keyPath: "opacity")
            g.values = old == 0 ? [0, 0.95, 0.2, 0.8, 0] : [0, 0.7, 0]
            g.duration = old == 0 ? 0.9 : 0.5
            g.preferredFrameRateRange = Self.midFPS
            glow.add(g, forKey: "flash")
        }
    }

    /// 对话跟进里「在等你」的数量
    func setWaiting(_ n: Int) {
        guard n != waiting else { return }
        waiting = n
        activity(); resolve()
    }

    func setCaption(_ text: String, alert: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        caption.string = text
        caption.foregroundColor = alert ? NSColor(srgbRed: 1, green: 0.75, blue: 0.5, alpha: 1).cgColor : NSColor(white: 0.85, alpha: 1).cgColor
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width + 18
        let r = CGRect(x: (Self.size.width - w) / 2, y: 2, width: w, height: 18)
        captionBg.frame = r
        caption.frame = r.insetBy(dx: 0, dy: 2)
        CATransaction.commit()
    }

    func setFacingLeft(_ left: Bool) {
        facingLeft = left
        let t = CATransform3DMakeTranslation(left ? -Self.shiftX : Self.shiftX, 0, 0)
        stage.transform = left ? CATransform3DScale(t, -1, 1, 1) : t
        // 镜像后数字会反过来，珠面再翻回去
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let f = left ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        redFace.transform = f; greenFace.transform = f
        CATransaction.commit()
        resolve(force: true)
    }

    /// 有新对话进来、或一个 AI 会话跑完：开心蹦一下
    func celebrate() { startOneShot(.cheer, 1.5) }

    /// 点开 / 收起面板时的小回应
    func poke(opening: Bool) {
        if opening { startOneShot(.poke, 1.0) } else if oneShot == nil, !dragging { startOneShot(.poke, 0.7, closing: true) }
    }
    private var closingPoke = false

    /// 被别的窗口完全挡住、或屏幕关了，就暂停动画省电
    func setPaused(_ p: Bool) {
        guard let l = layer else { return }
        if p, l.speed != 0 {
            let t = l.convertTime(CACurrentMediaTime(), from: nil)
            l.speed = 0; l.timeOffset = t
        } else if !p, l.speed == 0 {
            let t = l.timeOffset
            l.speed = 1; l.timeOffset = 0; l.beginTime = 0
            l.beginTime = l.convertTime(CACurrentMediaTime(), from: nil) - t
        }
    }

    // MARK: 状态判断

    private var base: DragonState {
        if waiting > 0 || badgeN > 0 { return .alert }
        if runningN > 0 { return .busy }
        return asleep ? .sleep : .idle
    }
    private var effective: DragonState {
        if dragging { return .drag }
        if let o = oneShot { return o }
        return base
    }

    private func startOneShot(_ s: DragonState, _ secs: Double, closing: Bool = false) {
        guard !dragging else { return }
        closingPoke = closing
        activity()
        oneShot = s
        oneShotWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.oneShot = nil; self?.resolve() }
        oneShotWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
        resolve(force: true)
    }

    /// 有任何动静就重新开始计「多久没动静」
    private func activity() {
        let wasAsleep = asleep
        asleep = false
        sleepWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.base == .idle, !self.hovering else { return }
            self.asleep = true; self.resolve()
        }
        sleepWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sleepAfter, execute: w)
        if wasAsleep { resolve() }
    }
    /// 多久没动静就打盹（秒）
    static var sleepAfter: Double = 300

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if window != nil, sleepWork == nil { activity() }
    }

    private func resolve(force: Bool = false) {
        let st = effective
        let key = "\(st.rawValue)|\(hovering && st != .drag)|\(facingLeft)|\(closingPoke)"
        if !force && key == shownKey { return }
        shownKey = key
        apply(st)
    }

    // MARK: 动作表

    private func T(_ l: CALayer, _ p: Prop, _ v: [CGFloat], _ dur: Double, times: [Double]? = nil, loop: Bool = true, delay: Double = 0, linear: Bool = false) -> Track {
        Track(layer: l, prop: p, values: v, times: times, dur: dur, loop: loop, delay: delay, linear: linear)
    }

    private func setStatic(_ l: CALayer, tx: CGFloat = 0, ty: CGFloat = 0, rot: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1) {
        l.transform = Self.compose(tx: tx, ty: ty, rot: rot, sx: sx, sy: sy)
    }
    private static func compose(tx: CGFloat, ty: CGFloat, rot: CGFloat, sx: CGFloat, sy: CGFloat) -> CATransform3D {
        var t = CATransform3DMakeTranslation(tx, -ty, 0)
        t = CATransform3DRotate(t, -rot * .pi / 180, 0, 0, 1)
        return CATransform3DScale(t, sx, sy, 1)
    }

    private enum Eyes { case open, happy, closed, sleepy }
    private func setFace(_ eyes: Eyes, mouth: String, brows: (CGFloat, CGFloat, CGFloat)? = nil) {
        whites.isHidden = eyes == .happy; pupils.isHidden = !(eyes == .open || eyes == .sleepy); lids.isHidden = eyes == .happy; happy.isHidden = eyes != .happy
        lids.transform = CATransform3DMakeScale(1, eyes == .closed ? 1 : (eyes == .sleepy ? 0.56 : 0.001), 1)
        mouthL.contents = mouths[mouth]
        if let b = brows {
            browA.opacity = 1; browB.opacity = 1
            browA.transform = Self.compose(tx: 0, ty: b.2, rot: b.0, sx: 1, sy: 1); browB.transform = Self.compose(tx: 0, ty: b.2, rot: b.1, sx: 1, sy: 1)
        } else { browA.opacity = 0; browB.opacity = 0 }
    }

    private func apply(_ st: DragonState) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // 先全部回到初始姿势
        animated.forEach { $0.removeAllAnimations() }
        fire.removeAllAnimations(); fire.birthRate = 0
        for l in animated { l.transform = CATransform3DIdentity }
        for l in [bubbleH, orbitG, sweatL, keyboardL] + zs + stars { l.opacity = 0 }
        shadowL.opacity = 1
        pupils.transform = CATransform3DIdentity; face.transform = CATransform3DIdentity
        let m: CGFloat = facingLeft ? -1 : 1   // 镜像后 z 字母会反过来，这里翻回去
        var tr: [Track] = []
        var fps = Self.lowFPS
        let gaze = hovering && (st == .idle || st == .alert || st == .busy)
        let blink = T(lids, .sy, [0.001, 0.001, 1, 0.001, 0.001], 4.6, times: [0, 0.9, 0.935, 0.97, 1], linear: true)

        switch st {
        case .idle:
            // 待机：身子缓缓起伏、头轻轻晃，舌头跟着晃，偶尔眨眼；眼珠乱转在「随机小动作」里
            setFace(.open, mouth: "smile")
            tr += [T(rig, .ty, [0, -1.2, 0], 3.6), T(bodyL, .sy, [1, 1.035, 1], 3.6), T(bodyL, .sx, [1, 0.99, 1], 3.6),
                   T(headG, .rot, [0, 2.5, 0, -2, 0], 7.2), T(headG, .ty, [0, -1, 0], 3.6, delay: 0.3),
                   T(tailL, .rot, hovering ? [-8, 10, -8] : [-4, 5, -4], hovering ? 0.8 : 3.0),
                   T(wingL, .rot, [0, -4, 0], 3.6, delay: 0.5), T(tongueL, .rot, [-5, 6, -5], 2.4),
                   T(armNear, .rot, [0, 4, 0], 3.6), T(shadowL, .sx, [1, 0.97, 1], 3.6), blink]
            if hovering { fps = Self.midFPS }
        case .alert:
            // 有事等你：抬头、举爪、头顶冒「!」，张嘴喊
            fps = Self.midFPS
            setFace(.open, mouth: "talk", brows: (-10, 10, -1.5))
            bubbleH.opacity = 1
            tr += [T(rig, .ty, [0, -3, 0], 0.9), T(bodyL, .sy, [1.04, 1.07, 1.04], 0.9),
                   T(headG, .rot, [-6, -8, -8, -3, -3, -6], 3.6, times: [0, 0.2, 0.45, 0.6, 0.85, 1]), T(headG, .ty, [-6, -8, -6], 0.9),
                   T(armNear, .rot, [-120, -95, -120], 0.7), T(wingL, .rot, [-6, -14, -6], 0.9), T(tailL, .rot, [-8, 10, -8], 0.8),
                   T(tongueL, .rot, [-8, 8, -8], 0.45),
                   T(bubbleH, .sy, [0.9, 1.1, 0.9], 0.9), T(bubbleH, .sx, [1.05, 0.95, 1.05], 0.9), T(bubbleH, .ty, [0, -3, 0], 0.9),
                   T(shadowL, .sx, [1, 0.92, 1], 0.9), blink]
            if !gaze { tr += [T(pupils, .tx, [0, -2, -2, 2, 2, 0], 3.6, times: [0, 0.2, 0.45, 0.6, 0.85, 1])] }
        case .busy:
            // AI 在跑：盯着键盘乱敲，眼珠往下专注，头顶小点绕圈
            fps = Self.midFPS
            setFace(.open, mouth: "flat", brows: (10, -10, 0.5))
            keyboardL.opacity = 1; orbitG.opacity = 1
            setStatic(pupils, tx: 0, ty: 9)
            tr += [T(rig, .ty, [0, -0.8, 0], 0.9), T(headG, .rot, [6, 8, 6], 1.2), T(headG, .ty, [2, 3, 2], 1.2),
                   T(armNear, .rot, [6, -16, 6], 0.26), T(armFar, .rot, [-6, 16, -6], 0.31), T(tailL, .rot, [-3, 5, -3], 1.6), T(wingL, .rot, [0, -2, 0], 1.2),
                   T(tongueL, .rot, [-14, -10, -14], 0.6), T(orbitG, .rot, [0, 360], 2.2, linear: true), T(shadowL, .sx, [1, 0.98, 1], 0.9), blink]
            if gaze { pupils.transform = CATransform3DIdentity }
        case .sleep:
            // 打盹：眼皮半耷拉、头往下低，舌头还挂在外面，冒 zzz
            fps = CAFrameRateRange(minimum: 6, maximum: 15, preferred: 10)
            setFace(.sleepy, mouth: "sleep")
            setStatic(wingL, rot: 6); setStatic(armNear, rot: 10); setStatic(tongueL, rot: 6, sy: 1.12)
            setStatic(pupils, ty: 8)
            tr += [T(headG, .rot, [9, 12, 9], 4.4), T(headG, .ty, [3, 4, 3], 4.4), T(bodyL, .sy, [1, 1.04, 1], 4.4), T(rig, .ty, [1, 1.8, 1], 4.4),
                   T(tailL, .rot, [6, 9, 6], 4.4), T(shadowL, .sx, [1, 1.02, 1], 4.4)]
            for (i, z) in zs.enumerated() {
                let d = Double(i) * 1.2
                tr += [T(z, .ty, [0, -16], 3.6, delay: d, linear: true), T(z, .tx, [0, 9 * m], 3.6, delay: d, linear: true),
                       T(z, .op, [0, 1, 1, 0], 3.6, times: [0, 0.2, 0.7, 1], delay: d, linear: true), T(z, .sx, [0.6 * m, 1.1 * m], 3.6, delay: d, linear: true), T(z, .sy, [0.6, 1.1], 3.6, delay: d, linear: true)]
            }
        case .cheer:
            // 刚完成：吐着舌头蹦一下、冒星星、喷一小口火
            fps = Self.highFPS
            setFace(.open, mouth: "grin")
            setStatic(pupils, ty: -2.5)
            let times: [Double] = [0, 0.3, 0.58, 0.8, 1]
            tr += [T(rig, .ty, [0, -15, 0, -7, 0], 0.95, times: times, loop: false), T(rig, .sy, [0.92, 1.05, 0.96, 1.02, 1], 0.95, times: times, loop: false),
                   T(headG, .rot, [0, -7, 5, -3, 0], 0.95, loop: false), T(armNear, .rot, [-140, -115, -140, -115, -140], 0.9, loop: false),
                   T(armFar, .rot, [115, 140, 115, 140, 115], 0.9, loop: false), T(wingL, .rot, [-16, 8, -16, 8, -16, 0], 1.0, loop: false),
                   T(tailL, .rot, [-10, 16, -10, 16, -10, 0], 0.9, loop: false), T(tongueL, .rot, [-16, 16, -16, 16, -8], 0.9, loop: false),
                   T(shadowL, .sx, [1, 0.72, 1, 0.86, 1], 0.95, times: times, loop: false)]
            let dirs: [(CGFloat, CGFloat)] = [(-30, -12), (26, -20), (-8, -26), (38, -4)]
            for (i, s) in stars.enumerated() {
                let d = 0.12 + Double(i) * 0.07
                tr += [T(s, .tx, [0, dirs[i].0], 0.9, loop: false, delay: d, linear: true), T(s, .ty, [0, dirs[i].1], 0.9, loop: false, delay: d, linear: true),
                       T(s, .sx, [0.3, 1.1, 0.4], 0.9, loop: false, delay: d, linear: true), T(s, .sy, [0.3, 1.1, 0.4], 0.9, loop: false, delay: d, linear: true),
                       T(s, .rot, [0, 90], 0.9, loop: false, delay: d, linear: true), T(s, .op, [0, 1, 1, 0], 0.9, times: [0, 0.15, 0.6, 1], loop: false, delay: d, linear: true)]
            }
            puff(delay: 0.25, secs: 0.45)
        case .poke:
            // 点开面板：咧嘴一乐（收起时只点一下头、眨下眼）
            fps = Self.highFPS
            if closingPoke {
                setFace(.open, mouth: "smile")
                tr += [T(headG, .rot, [0, 7, 0], 0.4, loop: false), T(lids, .sy, [0.001, 1, 0.001], 0.3, loop: false, linear: true), T(rig, .ty, [0, 1.5, 0], 0.4, loop: false)]
            } else {
                setFace(.open, mouth: "grin")
                setStatic(pupils, ty: -2)
                tr += [T(rig, .ty, [0, -8, 0, -3, 0], 0.6, times: [0, 0.3, 0.6, 0.8, 1], loop: false), T(rig, .sy, [0.92, 1.05, 0.97, 1], 0.5, loop: false),
                       T(rig, .sx, [1.06, 0.97, 1.02, 1], 0.5, loop: false), T(headG, .rot, [0, -5, 3, 0], 0.6, loop: false),
                       T(armNear, .rot, [-110, -85, -110, -85, -110, 0], 0.9, loop: false),
                       T(wingL, .rot, [-10, 5, -10, 0], 0.5, loop: false), T(tailL, .rot, [-8, 12, -8, 6, -4], 0.6, loop: false), T(tongueL, .rot, [-12, 12, -6, 0], 0.6, loop: false)]
            }
        case .drag:
            // 被拖动：被拎起来，身子甩、眼珠各转各的、舌头乱甩、冒汗
            fps = Self.highFPS
            setFace(.open, mouth: "wobble", brows: (-14, 14, -1.5))
            sweatL.opacity = 1; shadowL.opacity = 0.45
            tr += [T(rig, .ty, [-10, -14, -10], 0.34), T(rig, .rot, [-5, 5, -5], 0.5), T(bodyL, .sx, [0.96, 1.04, 0.96], 0.3), T(wingL, .rot, [-16, 12, -16], 0.2),
                   T(tailL, .rot, [-12, 22, -12], 0.26), T(footB, .rot, [-18, 14, -18], 0.32), T(footF, .rot, [14, -18, 14], 0.29),
                   T(armNear, .rot, [-62, 22, -62], 0.22), T(armFar, .rot, [62, -22, 62], 0.26), T(headG, .rot, [-7, 7, -7], 0.23),
                   T(tongueL, .rot, [-22, 22, -22], 0.18),
                   T(pupA, .tx, [0, 3, 0, -3, 0], 0.5), T(pupA, .ty, [-3, 0, 3, 0, -3], 0.5),
                   T(pupB, .tx, [0, -3, 0, 3, 0], 0.42), T(pupB, .ty, [3, 0, -3, 0, 3], 0.42),
                   T(sweatL, .ty, [0, 6, 0], 0.5), T(sweatL, .sy, [1, 1.12, 1], 0.5), T(shadowL, .sx, [0.6, 0.55, 0.6], 0.34)]
        }
        // 抬着头看鼠标的静态偏移
        if gaze { applyLook(animatedPupils: false) }
        CATransaction.commit()
        tr = withTip(tr)
        current = tr
        if !offscreen { install(tr, fps: fps) }
        scheduleExtra(st)
    }

    /// 身子、尾巴的动作原样复制给尾尖珠子的影子层；珠子本身反向转回来大半，保持基本竖直、只轻轻晃
    private func withTip(_ tr: [Track]) -> [Track] {
        var out = tr
        for t in tr {
            if t.layer === rig { out.append(Track(layer: tipRig, prop: t.prop, values: t.values, times: t.times, dur: t.dur, loop: t.loop, delay: t.delay, linear: t.linear)) }
            if t.layer === tailL {
                out.append(Track(layer: tipTail, prop: t.prop, values: t.values, times: t.times, dur: t.dur, loop: t.loop, delay: t.delay, linear: t.linear))
                if t.prop == .rot {
                    // 绳子整体抵消尾巴的转动，保持往下垂；再晚一点点、小幅度地跟着尾巴摆，像坠子有惯性
                    out.append(Track(layer: tipHolder, prop: .rot, values: t.values.map { -$0 }, times: t.times, dur: t.dur, loop: t.loop, delay: t.delay, linear: t.linear))
                    out.append(Track(layer: swingL, prop: .rot, values: t.values.map { $0 * 0.45 }, times: t.times, dur: t.dur, loop: t.loop, delay: t.delay + min(0.18, t.dur * 0.14), linear: t.linear))
                }
            }
        }
        return out
    }

    /// 眼睛和脸跟着鼠标转（只在鼠标悬停时调用）
    private func applyLook(animatedPupils: Bool) {
        let h = hovering
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pupils.transform = h ? Self.compose(tx: look.x * 6, ty: look.y * 6, rot: 0, sx: 1, sy: 1) : CATransform3DIdentity
        // 悬停时两颗眼珠不再斗鸡，一起盯着鼠标的方向
        pupA.transform = h ? Self.compose(tx: 3.6, ty: 3.6, rot: 0, sx: 1, sy: 1) : CATransform3DIdentity
        pupB.transform = h ? Self.compose(tx: -4.4, ty: 4.6, rot: 0, sx: 1, sy: 1) : CATransform3DIdentity
        face.transform = h ? Self.compose(tx: look.x * 1.8, ty: look.y * 1.0, rot: 0, sx: 1, sy: 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    private func puff(delay: Double, secs: Double) {
        if offscreen { return }
        let a = CAKeyframeAnimation(keyPath: "birthRate")
        a.values = [0, 1, 1, 0]; a.keyTimes = [0, 0.05, 0.9, 1]
        a.duration = secs; a.beginTime = fire.convertTime(CACurrentMediaTime(), from: nil) + delay; a.fillMode = .backwards
        a.preferredFrameRateRange = Self.highFPS
        fire.add(a, forKey: "puff")
    }

    private func install(_ tracks: [Track], fps: CAFrameRateRange, keyPrefix: String = "t") {
        for t in tracks {
            let a = CAKeyframeAnimation(keyPath: Self.keyPath(t.prop))
            a.values = t.values.map { NSNumber(value: Double(Self.convert(t.prop, $0))) }
            let n = t.values.count
            a.keyTimes = (t.times ?? (0..<n).map { Double($0) / Double(max(n - 1, 1)) }).map { NSNumber(value: $0) }
            a.duration = t.dur
            a.calculationMode = t.linear ? .linear : .cubic
            if t.loop { a.repeatCount = .infinity }
            if t.delay > 0 { a.beginTime = t.layer.convertTime(CACurrentMediaTime(), from: nil) + t.delay; a.fillMode = .backwards }
            a.preferredFrameRateRange = fps
            t.layer.add(a, forKey: "\(keyPrefix).\(t.prop)")
        }
    }
    private static func keyPath(_ p: Prop) -> String {
        switch p { case .tx: "transform.translation.x"; case .ty: "transform.translation.y"; case .rot: "transform.rotation.z"
        case .sx: "transform.scale.x"; case .sy: "transform.scale.y"; case .op: "opacity" }
    }
    private static func convert(_ p: Prop, _ v: CGFloat) -> CGFloat {
        switch p { case .ty: -v; case .rot: -v * .pi / 180; default: v }
    }

    // MARK: 待机时偶尔做点小动作（不是一直动）

    private func scheduleExtra(_ st: DragonState) {
        extraWork?.cancel()
        guard !offscreen, st == .idle else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.effective == .idle else { return }
            self.doExtra()
            self.scheduleExtra(.idle)
        }
        extraWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 7...12), execute: w)
    }
    func doExtra(_ n: Int? = nil) {
        let pick = n ?? Int.random(in: 0..<5)
        var tr: [Track] = []
        switch pick {
        case 0:   // 眼珠乱转：两颗各转各的
            tr = [T(pupA, .tx, [0, -4, -6, -3, 2, 0], 2.2, loop: false), T(pupA, .ty, [0, -4, 0, 4, 2, 0], 2.2, loop: false),
                  T(pupB, .tx, [0, 4, 6, 3, -2, 0], 2.0, loop: false), T(pupB, .ty, [0, 3, 0, -4, -2, 0], 2.0, loop: false)]
        case 1:   // 连眨两下
            tr = [T(lids, .sy, [0.001, 1, 0.001, 0.001, 1, 0.001], 0.7, times: [0, 0.15, 0.3, 0.5, 0.65, 0.8], loop: false, linear: true)]
        case 2:   // 甩甩尾巴、晃晃舌头
            tr = [T(tailL, .rot, [-4, 18, -10, 16, -8, -4], 1.0, loop: false), T(tongueL, .rot, [-5, 14, -12, 10, -5], 1.0, loop: false)]
        case 3:   // 伸个翅膀
            tr = [T(wingL, .rot, [0, -12, -12, 0], 1.4, times: [0, 0.3, 0.7, 1], loop: false), T(headG, .rot, [0, -4, -4, 0], 1.4, times: [0, 0.3, 0.7, 1], loop: false)]
        default:  // 打个小喷嚏式的小火苗
            tr = [T(headG, .rot, [0, -8, 2, 0], 0.7, loop: false)]
            mouthL.contents = mouths["grin"]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.mouthL.contents = self?.mouths["smile"] }
            puff(delay: 0.2, secs: 0.4)
        }
        guard !offscreen else { return }
        install(withTip(tr), fps: Self.midFPS, keyPrefix: "x")
    }

    // MARK: 离屏渲染（核对用）

    /// 给核对用：直接摆出某个状态，不靠真实信号
    func preview(_ st: DragonState, hover: Bool = false, look: CGPoint = .zero) {
        hovering = hover; self.look = look
        waiting = 0; badgeN = 0; runningN = 0; asleep = false; oneShot = nil; dragging = false
        switch st {
        case .alert: waiting = 1
        case .busy: runningN = 1
        case .sleep: asleep = true
        case .cheer, .poke: oneShot = st
        case .drag: dragging = true
        case .idle: break
        }
        closingPoke = false
        apply(effective)
        if hover { applyLook(animatedPupils: false) }
    }

    /// 核对用：尾尖鬃毛顶此刻在画面里的位置（左上角为原点、向下为正）
    func tipPoint() -> CGPoint {
        guard let root = layer else { return .zero }
        let p = tipHolder.convert(CGPoint.zero, to: root)
        return CGPoint(x: p.x, y: Self.size.height - p.y)
    }

    /// 核对用：尾尖珠子显示这两个数（不改变小龙状态）
    func previewBeads(red: Int, green: Int) { beadOverride = (red, green); refreshBeads() }

    /// 取这个状态在第 t 秒的样子（核对用）
    func pose(at t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        var per: [ObjectIdentifier: (CALayer, [Prop: CGFloat])] = [:]
        for tr in current {
            var tt = t - tr.delay
            if tt < 0 { tt = 0 }
            if tr.loop { tt = tt.truncatingRemainder(dividingBy: tr.dur) } else { tt = min(tt, tr.dur) }
            let f = tr.dur > 0 ? tt / tr.dur : 0
            let n = tr.values.count
            let times = tr.times ?? (0..<n).map { Double($0) / Double(max(n - 1, 1)) }
            var v = tr.values[n - 1]
            if f <= times[0] { v = tr.values[0] } else {
                for i in 1..<n where f <= times[i] {
                    let u = CGFloat((f - times[i - 1]) / max(times[i] - times[i - 1], 1e-6))
                    v = tr.values[i - 1] + (tr.values[i] - tr.values[i - 1]) * u; break
                }
            }
            let id = ObjectIdentifier(tr.layer)
            var e = per[id] ?? (tr.layer, [:]); e.1[tr.prop] = v; per[id] = e
        }
        for (_, (l, d)) in per {
            if let o = d[.op] { l.opacity = Float(o) }
            if d.keys.contains(where: { $0 != .op }) {
                l.transform = Self.compose(tx: d[.tx] ?? 0, ty: d[.ty] ?? 0, rot: d[.rot] ?? 0, sx: d[.sx] ?? 1, sy: d[.sy] ?? 1)
            }
        }
        CATransaction.commit()
    }

    /// 核对/做交互稿素材用：藏起底下的文字和角标
    func hideChrome() { showChrome(false) }
    func showChrome(_ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        caption.isHidden = !on; captionBg.isHidden = !on
        CATransaction.commit()
        chromeOn = on
        refreshBeads()
    }

    /// 把当前画面渲染成一张图（scale 倍）
    func image(scale: CGFloat, background: CGColor? = nil) -> CGImage? {
        guard let l = layer else { return nil }
        let w = Int(Self.size.width * scale), h = Int(Self.size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: DragonArt.cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        if let b = background { ctx.setFillColor(b); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        ctx.scaleBy(x: scale, y: scale)
        l.layoutIfNeeded()
        l.render(in: ctx)
        return ctx.makeImage()
    }

    // MARK: 点击、拖动、悬停

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a); area = a
    }
    override func mouseEntered(with e: NSEvent) {
        guard !dragging else { return }
        hovering = true
        activity()
        updateLook(e)
        resolve(force: true)
        applyLook(animatedPupils: false)
    }
    override func mouseMoved(with e: NSEvent) {
        guard hovering, !dragging else { return }
        updateLook(e); applyLook(animatedPupils: false)
    }
    override func mouseExited(with e: NSEvent) {
        guard hovering else { return }
        hovering = false; look = .zero
        resolve(force: true)
    }
    private func updateLook(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let ax = (facingLeft ? Self.size.width - p.x : p.x) - Self.shiftX
        let ay = (Self.size.height - p.y) - DragonArt.oy
        look = CGPoint(x: min(max((ax - 80) / 60, -1), 1), y: min(max((ay - 46) / 50, -1), 1))
    }

    /// 按下后鼠标移动超过这么多（屏幕点）就算拖动，松手不再当成点击
    static let dragThreshold: CGFloat = 3
    /// 鼠标当前在屏幕上的位置；核对用的模拟测试会替换它
    static var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// 按下时窗口的位置；拖动时窗口 = 按下时位置 + 鼠标移动的距离
    private var downOrigin: NSPoint = .zero
    /// 这次按下是否已经移动超过阈值（算拖动）。只在按下时清零，松手时据此决定是点击还是拖动
    private var movedSinceDown = false

    // 以前用系统窗口拖动（performDrag），但它要的是「按下」那个事件、调用后立刻返回、松手事件可能不再送来，
    // 而旧代码在「移动」时才调用、又以为它会等到松手才返回，结果系统经常没接管拖动（拖不动），
    // 拖动标记又被立刻清掉，松手时就被当成了点击、弹出面板。现在改成自己按鼠标位移挪窗口。
    override func menu(for event: NSEvent) -> NSMenu? {
        PetCapture.shared.menu()
    }

    override func mouseDown(with e: NSEvent) {
        downAt = Self.mouseLocation()
        downOrigin = window?.frame.origin ?? .zero
        movedSinceDown = false
        dragging = false
    }
    override func mouseDragged(with e: NSEvent) {
        guard let w = window else { return }
        let p = Self.mouseLocation()
        let dx = p.x - downAt.x, dy = p.y - downAt.y
        if !movedSinceDown {
            guard hypot(dx, dy) > Self.dragThreshold else { return }
            movedSinceDown = true
            hovering = false; look = .zero
            dragging = true
            onDragStart()
        }
        // 用按下时的位置加上总位移，鼠标在龙身上的抓点始终不变，不会越拖越偏
        w.setFrameOrigin(NSPoint(x: downOrigin.x + dx, y: downOrigin.y + dy))
    }
    override func mouseUp(with e: NSEvent) {
        guard movedSinceDown else { onClick(); return }
        movedSinceDown = false
        // 松手那一刻按鼠标最终位置再落一次，保存的位置和屏幕上看到的一致
        if let w = window {
            let p = Self.mouseLocation()
            w.setFrameOrigin(NSPoint(x: downOrigin.x + p.x - downAt.x, y: downOrigin.y + p.y - downAt.y))
        }
        dragging = false
        activity()
        onDragEnd()
        // 松手后鼠标还在小龙身上
        if let w = window, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) { hovering = true; resolve(force: true) }
    }
}
