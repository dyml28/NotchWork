import AppKit

/// 应用图标：和悬浮小龙用同一套部件画出来
enum DragonIcon {
    static func master() -> CGImage {
        let S = 1024
        let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: DragonArt.cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(S)); ctx.scaleBy(x: 1, y: -1)   // 向下为正，和小龙的设计坐标一致
        ctx.setLineJoin(.round); ctx.setLineCap(.round)
        let A = DragonArt.self
        let box = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: box, cornerWidth: 186, cornerHeight: 186, transform: nil)
        // 投影
        ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: A.c(0x3A0508, 0.5))
        ctx.setFillColor(A.c(0x8A1620)); ctx.addPath(shape); ctx.fillPath(); ctx.restoreGState()
        // 底色：上亮下深的靛紫
        ctx.saveGState(); ctx.addPath(shape); ctx.clip()
        let g = CGGradient(colorsSpace: A.cs, colors: [A.c(0xE8574A), A.c(0xB8262C), A.c(0x6E0E18)] as CFArray, locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
        // 小龙背后的柔光
        let glow = CGGradient(colorsSpace: A.cs, colors: [A.c(0xFFD98A, 0.55), A.c(0xFFD98A, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 520, y: 470), startRadius: 0, endCenter: CGPoint(x: 520, y: 470), endRadius: 430, options: [])
        // 星星点缀
        for (x, y, r, col) in [(850.0, 262.0, 24.0, 0xFFE066), (196.0, 800.0, 18.0, 0xFFF3C4)] as [(CGFloat, CGFloat, CGFloat, Int)] {
            ctx.saveGState(); ctx.translateBy(x: x, y: y)
            A.star(ctx, CGRect(x: -r, y: -r, width: r * 2, height: r * 2), UInt32(col)); ctx.restoreGState()
        }
        // 地面软影
        ctx.saveGState(); ctx.translateBy(x: 512, y: 826); ctx.scaleBy(x: 1, y: 0.16)
        let sg = CGGradient(colorsSpace: A.cs, colors: [A.c(0x3A0508, 0.0), A.c(0x3A0508, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(sg, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 360, options: []); ctx.restoreGState()
        // 龙头为主：大白眼、斗鸡眼、吐舌头、长弯角
        let k: CGFloat = 6.9
        ctx.saveGState(); ctx.translateBy(x: 512, y: 520); ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -80, y: -41)
        A.drawHead(ctx)
        ctx.restoreGState()
        // 顶部一道玻璃高光
        let hl = CGGradient(colorsSpace: A.cs, colors: [A.c(0xFFFFFF, 0.20), A.c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
        ctx.restoreGState()
        ctx.setStrokeColor(A.c(0xFFFFFF, 0.16)); ctx.setLineWidth(3); ctx.addPath(shape); ctx.strokePath()
        return ctx.makeImage()!
    }

    static func scaled(_ img: CGImage, _ px: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: DragonArt.cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: px, height: px))
        return ctx.makeImage()!
    }

    static func png(_ img: CGImage, to path: String) {
        let rep = NSBitmapImageRep(cgImage: img)
        if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: path)) }
    }

    /// 写出 .iconset 目录（再由 iconutil 打成 .icns）
    static func writeIconset(_ dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = master()
        let list: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                                      ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
        for (n, px) in list { png(px == 1024 ? m : scaled(m, px), to: "\(dir)/icon_\(n).png") }
    }
}

/// 调试用：NOTCH_ICON=目录 只生成应用图标 iconset 后退出；NOTCH_DRAGON_SNAP=目录 把各状态离屏渲染成图片后退出
@MainActor
enum DragonSnap {
    static func runIcon(_ dir: String, done: @escaping () -> Void) {
        DragonIcon.writeIconset(dir)
        done()
    }

    static func newCtx(_ w: Int, _ h: Int, _ bg: CGColor?) -> CGContext {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: DragonArt.cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        if let b = bg { ctx.setFillColor(b); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        return ctx
    }
    static func run(_ dir: String, done: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: "\(dir)/states", withIntermediateDirectories: true)
        let v = DragonView(offscreen: true)
        let A = DragonArt.self
        struct Case { let key: String; let name: String; let st: DragonState; let hover: Bool; let look: CGPoint; let t: Double; let cap: String }
        let cases: [Case] = [
            Case(key: "idle", name: "待机", st: .idle, hover: false, look: .zero, t: 0.3, cap: "都处理完了"),
            Case(key: "hover", name: "悬停", st: .idle, hover: true, look: CGPoint(x: 0.8, y: -0.3), t: 0.15, cap: "都处理完了"),
            Case(key: "alert", name: "等你处理", st: .alert, hover: false, look: .zero, t: 0.45, cap: "10 个在等你"),
            Case(key: "busy", name: "AI在跑", st: .busy, hover: false, look: .zero, t: 0.15, cap: "AI 在做 3 个"),
            Case(key: "cheer", name: "刚完成", st: .cheer, hover: false, look: .zero, t: 0.3, cap: "都处理完了"),
            Case(key: "sleep", name: "打盹", st: .sleep, hover: false, look: .zero, t: 2.4, cap: "都处理完了"),
            Case(key: "drag", name: "被拖动", st: .drag, hover: false, look: .zero, t: 0.1, cap: "都处理完了"),
            Case(key: "poke", name: "点开面板", st: .poke, hover: false, look: .zero, t: 0.2, cap: "都处理完了"),
        ]
        let dark = A.c(0x1E1E26), light = A.c(0xE9E8EE)
        // 尾尖一串珠子的几种情况：只有红、只有绿、两个都有、两位数和 99+
        let combos: [(String, Int, Int)] = [("只有红", 5, 0), ("只有绿", 0, 3), ("都有", 2, 4), ("两位数", 12, 120)]
        func defaultBeads(_ st: DragonState) -> (Int, Int) { st == .alert ? (5, 0) : st == .busy ? (0, 3) : (0, 0) }
        func shot(_ cs: Case, left: Bool, scale: CGFloat, bg: CGColor?, chrome: Bool, beads: (Int, Int)? = nil, t: Double? = nil) -> CGImage? {
            v.setFacingLeft(left)
            v.setCaption(cs.cap, alert: cs.st == .alert)
            v.preview(cs.st, hover: cs.hover, look: cs.look)
            let b = beads ?? defaultBeads(cs.st)
            v.previewBeads(red: b.0, green: b.1)
            v.pose(at: t ?? cs.t)
            v.showChrome(chrome)
            return v.image(scale: scale, background: bg)
        }
        let cw = Int(DragonView.size.width * 2), ch = Int(DragonView.size.height * 2)
        // 每个状态：朝右、朝左各一张，按 Retina 屏实际像素（2 倍）
        for cs in cases {
            for left in [false, true] {
                if let im = shot(cs, left: left, scale: 2, bg: dark, chrome: true) { DragonIcon.png(im, to: "\(dir)/states/\(cs.key)-\(left ? "左" : "右").png") }
            }
            // 尾尖一串珠子：每个状态一张，8 格 = 4 种珠子情况 × 朝右/朝左
            let sheet = newCtx(cw * 8, ch, dark)
            for (i, cb) in combos.enumerated() {
                for (j, left) in [false, true].enumerated() {
                    if let im = shot(cs, left: left, scale: 2, bg: dark, chrome: true, beads: (cb.1, cb.2)) { sheet.draw(im, in: CGRect(x: (i * 2 + j) * cw, y: 0, width: cw, height: ch)) }
                }
            }
            if let im = sheet.makeImage() { DragonIcon.png(im, to: "\(dir)/珠子-\(cs.name).png") }
            // 动作过程：同一状态按时间取 8 帧（两个珠子都有、两位数），看珠子是不是一直粘在尾尖
            for left in [false, true] {
                let strip = newCtx(cw * 8, ch, light)
                let dur = cs.st == .sleep ? 4.4 : (cs.st == .cheer ? 1.0 : 0.9)
                for k in 0..<8 {
                    if let im = shot(cs, left: left, scale: 2, bg: light, chrome: true, beads: (12, 4), t: dur * Double(k) / 8) { strip.draw(im, in: CGRect(x: k * cw, y: 0, width: cw, height: ch)) }
                }
                if let im = strip.makeImage() { DragonIcon.png(im, to: "\(dir)/过程-\(cs.name)-\(left ? "左" : "右").png") }
            }
        }
        // 所有状态一张总表：每行一个状态，四格 = 朝右/朝左 × 深色/浅色背景，2 倍像素（等于桌面实际清晰度）
        let sheet = newCtx(cw * 4, ch * cases.count, nil)
        for (r, cs) in cases.enumerated() {
            for (c, (left, bg)) in [(false, dark), (true, dark), (false, light), (true, light)].enumerated() {
                if let im = shot(cs, left: left, scale: 2, bg: bg, chrome: true) { sheet.draw(im, in: CGRect(x: c * cw, y: (cases.count - 1 - r) * ch, width: cw, height: ch)) }
            }
        }
        if let im = sheet.makeImage() { DragonIcon.png(im, to: "\(dir)/全部状态.png") }
        // 交互稿素材：透明底、不带文字标签和珠子
        for cs in cases { if let im = shot(cs, left: false, scale: 2, bg: nil, chrome: false) { DragonIcon.png(im, to: "\(dir)/states/sp-\(cs.key).png") } }
        // 交互稿素材：每个状态尾尖的位置（朝右、透明素材那一帧），演示里把珠子放到这里
        var tips: [String] = []
        for cs in cases { _ = shot(cs, left: false, scale: 1, bg: nil, chrome: false); let p = v.tipPoint(); tips.append("\"\(cs.key)\":[\(Int(p.x.rounded())),\(Int(p.y.rounded()))]") }
        try? ("{" + tips.joined(separator: ",") + "}").write(toFile: "\(dir)/states/tips.json", atomically: true, encoding: .utf8)
        // 交互稿素材：只有珠子的小龙（待机姿势、透明底），给演示用
        let idle = cases[0]
        for (k, b) in [("both", (3, 2)), ("red", (3, 0)), ("green", (0, 2))] as [(String, (Int, Int))] {
            if let im = shot(idle, left: false, scale: 2, bg: nil, chrome: true, beads: b) { DragonIcon.png(im, to: "\(dir)/states/sp-beads-\(k).png") }
        }
        done()
    }
}
