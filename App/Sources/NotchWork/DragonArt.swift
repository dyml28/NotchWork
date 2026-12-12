import AppKit
import CoreGraphics

/// 小龙的所有「画法」都放在这里：每个部件画成一张高清小图，动起来时只挪动、旋转这些小图。
/// 坐标一律是「设计坐标」：原点在左上角，向下为 y 正方向，整张画布 160×154，小龙趴在 y≈112 的地面上。
/// 应用图标也复用这里的部件，所以图标和悬浮的小龙永远是同一个形象。
///
/// 第四版形象：「憨憨中国龙」。橄榄黄绿的东方龙，长条身子盘在地上，
/// 头大、两只又长又弯的角、脸侧一圈尖鬃毛；特别大的白眼球配很小的黑眼珠（斗鸡眼）；
/// 大圆鼻头两个鼻孔；嘴角两颗小獠牙，粉舌头歪着吐在外面。
enum DragonArt {
    static let W: CGFloat = 160
    static let H: CGFloat = 154
    /// 设计坐标比画布往上留出的空位（给角尖、头顶的气泡、zzz 用）
    static let oy: CGFloat = 14

    static let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    static func c(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: cs, components: [CGFloat((v >> 16) & 0xff) / 255, CGFloat((v >> 8) & 0xff) / 255, CGFloat(v & 0xff) / 255, a])!
    }

    // 调色板（取自参考原图）
    static let ink = c(0x15120A)          // 描边：近黑
    static let bodyTop: UInt32 = 0xC2B43C, bodyBot: UInt32 = 0x998B22    // 身体：橄榄黄绿
    static let darkTop: UInt32 = 0x9C8F27, darkBot: UInt32 = 0x756A15    // 暗一档：远处的脚
    static let bellyTop: UInt32 = 0xCFC250, bellyBot: UInt32 = 0xAD9F32  // 腹甲：同色系浅一档
    static let hornTop: UInt32 = 0xC9BB44, hornBot: UInt32 = 0x998B22    // 角：和身体同色
    static let tongueTop: UInt32 = 0xF2AE9C, tongueBot: UInt32 = 0xD8806F
    static let lidColor: UInt32 = 0xB9A932

    // MARK: 画图小工具

    /// 把一个矩形范围画成一张 3 倍清晰度的图（设计坐标，向下为正）
    static func img(_ r: CGRect, _ draw: (CGContext) -> Void) -> CGImage {
        let s: CGFloat = 3
        let w = Int(ceil(r.width * s)), h = Int(ceil(r.height * s))
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: s, y: -s); ctx.translateBy(x: -r.minX, y: -r.minY)
        ctx.setLineJoin(.round); ctx.setLineCap(.round); ctx.setShouldAntialias(true)
        draw(ctx)
        return ctx.makeImage()!
    }

    static func fillV(_ ctx: CGContext, _ p: CGPath, _ top: UInt32, _ bot: UInt32) {
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        let bb = p.boundingBox
        let g = CGGradient(colorsSpace: cs, colors: [c(top), c(bot)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: bb.midX, y: bb.minY), end: CGPoint(x: bb.midX, y: bb.maxY), options: [])
        ctx.restoreGState()
    }
    static func stroke(_ ctx: CGContext, _ p: CGPath, _ color: CGColor = ink, _ lw: CGFloat = 2) {
        ctx.saveGState(); ctx.addPath(p); ctx.setStrokeColor(color); ctx.setLineWidth(lw); ctx.strokePath(); ctx.restoreGState()
    }
    /// 填渐变并描边
    static func solid(_ ctx: CGContext, _ p: CGPath, _ top: UInt32, _ bot: UInt32, lw: CGFloat = 2) {
        fillV(ctx, p, top, bot); stroke(ctx, p, ink, lw)
    }
    /// 在路径里面、偏向某一侧压一层阴影（或亮边），做出体积感
    static func crescent(_ ctx: CGContext, _ p: CGPath, dx: CGFloat, dy: CGFloat, _ color: CGColor) {
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        let bb = p.boundingBox.insetBy(dx: -30, dy: -30)
        ctx.addRect(bb)
        var t = CGAffineTransform(translationX: dx, y: dy)
        if let q = p.copy(using: &t) { ctx.addPath(q) }
        ctx.setFillColor(color); ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }
    static func ell(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x, y: y, width: w, height: h), transform: nil)
    }
    static func dot(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor) {
        ctx.setFillColor(color); ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    static func bez(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u*u*u*a.x + 3*u*u*t*b.x + 3*u*t*t*c.x + t*t*t*d.x,
                       y: u*u*u*a.y + 3*u*u*t*b.y + 3*u*t*t*c.y + t*t*t*d.y)
    }
    /// 沿一串点画一根「由粗渐细」的圆管（尾巴、手臂用），带描边和渐变
    static func tube(_ ctx: CGContext, _ pts: [CGPoint], r0: CGFloat, r1: CGFloat, top: UInt32, bot: UInt32, lw: CGFloat = 2) {
        let n = pts.count
        func r(_ i: Int) -> CGFloat { r0 + (r1 - r0) * CGFloat(i) / CGFloat(max(n - 1, 1)) }
        ctx.setFillColor(ink)
        for (i, p) in pts.enumerated() { let rr = r(i) + lw * 0.85; ctx.fillEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)) }
        let u = CGMutablePath()
        for (i, p) in pts.enumerated() { let rr = r(i); u.addEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)) }
        fillV(ctx, u, top, bot)
        crescent(ctx, u, dx: 1.6, dy: 2.2, c(0x4C1D95, 0.0))
        // 上沿一道亮光
        ctx.saveGState(); ctx.addPath(u); ctx.clip()
        ctx.setStrokeColor(c(0xFFFFFF, 0.28)); ctx.setLineWidth(1.6)
        ctx.beginPath()
        for (i, p) in pts.enumerated() { let q = CGPoint(x: p.x - 0.2, y: p.y - r(i) * 0.45); if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) } }
        ctx.strokePath(); ctx.restoreGState()
    }

    /// 好几个椭圆合成一块（脑袋 + 嘴筒），外面只有一圈描边，接缝处没有线
    static func blob(_ ctx: CGContext, _ parts: [CGPath], _ top: UInt32, _ bot: UInt32, lw: CGFloat, shade: Bool = true) {
        let u = CGMutablePath(); parts.forEach { u.addPath($0) }
        ctx.saveGState(); ctx.setStrokeColor(ink); ctx.setLineWidth(lw * 2); ctx.addPath(u); ctx.strokePath(); ctx.restoreGState()
        let bb = u.boundingBox
        ctx.saveGState(); ctx.addPath(u); ctx.clip()
        let g = CGGradient(colorsSpace: cs, colors: [c(top), c(bot)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: bb.midX, y: bb.minY), end: CGPoint(x: bb.midX, y: bb.maxY), options: [])
        if shade {
            // 右下压一层淡淡的暗面，左上一点柔光，做出圆润感（不画硬边）
            let d = CGGradient(colorsSpace: cs, colors: [c(0x2A1060, 0), c(0x2A1060, 0.14)] as CFArray, locations: [0.6, 1])!
            ctx.drawLinearGradient(d, start: CGPoint(x: bb.minX, y: bb.minY), end: CGPoint(x: bb.maxX, y: bb.maxY), options: [])
            let h = CGGradient(colorsSpace: cs, colors: [c(0xFFFFFF, 0.30), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
            let hc = CGPoint(x: bb.minX + bb.width * 0.34, y: bb.minY + bb.height * 0.26)
            ctx.drawRadialGradient(h, startCenter: hc, startRadius: 0, endCenter: hc, endRadius: min(bb.width, bb.height) * 0.42, options: [])
        }
        ctx.restoreGState()
    }
    static func spike(_ ctx: CGContext, _ b: CGPoint, _ tip: CGPoint, _ w: CGFloat, _ top: UInt32, _ bot: UInt32, lw: CGFloat = 1.6) {
        let dx = tip.x - b.x, dy = tip.y - b.y, L = max(hypot(dx, dy), 0.001), nx = -dy / L * w, ny = dx / L * w
        let p = CGMutablePath()
        p.move(to: CGPoint(x: b.x + nx, y: b.y + ny))
        p.addQuadCurve(to: tip, control: CGPoint(x: b.x + dx * 0.6 + nx * 0.45, y: b.y + dy * 0.6 + ny * 0.45))
        p.addQuadCurve(to: CGPoint(x: b.x - nx, y: b.y - ny), control: CGPoint(x: b.x + dx * 0.6 - nx * 0.45, y: b.y + dy * 0.6 - ny * 0.45))
        p.closeSubpath()
        solid(ctx, p, top, bot, lw: lw)
    }

    // MARK: 部件（设计坐标）
    // 照参考原图复刻：正面的头，脸两侧鼓出两只大白眼，角和身体同色、粗粗的往外再往上弯成 C 字，
    // 圆球鼻头单独描边，脸两侧一圈尖鬃，额头正中一道点线背脊，嘴角两颗下獠牙，橙粉舌头往右下吐。

    static func normals(_ pts: [CGPoint]) -> [CGPoint] {
        (0..<pts.count).map { i in
            let a = pts[max(i - 1, 0)], b = pts[min(i + 1, pts.count - 1)]
            let dx = b.x - a.x, dy = b.y - a.y, L = max(hypot(dx, dy), 0.001)
            return CGPoint(x: dy / L, y: -dx / L)
        }
    }
    static func union(_ pts: [CGPoint], _ r: (Int) -> CGFloat) -> CGMutablePath {
        let u = CGMutablePath()
        for (i, p) in pts.enumerated() { let rr = r(i); u.addEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)) }
        return u
    }
    /// 一段长身子：粗黑描边、同色暗面、正中一条一节一节的腹甲（bellyOff 是腹甲偏离中线的比例）
    static func serpent(_ ctx: CGContext, _ pts: [CGPoint], r0: CGFloat, r1: CGFloat, belly: Bool, bellyOff: CGFloat = 0, plateStep: Int = 4) {
        let n = pts.count, nm = normals(pts)
        func r(_ i: Int) -> CGFloat { r0 + (r1 - r0) * CGFloat(i) / CGFloat(max(n - 1, 1)) }
        let u = union(pts, r)
        ctx.saveGState(); ctx.setStrokeColor(ink); ctx.setLineWidth(5); ctx.addPath(u); ctx.strokePath(); ctx.restoreGState()
        fillV(ctx, u, bodyTop, bodyBot)
        ctx.saveGState(); ctx.addPath(u); ctx.clip()
        // 一侧压暗面
        ctx.setStrokeColor(c(0x4E4508, 0.35)); ctx.setLineWidth(r0 * 0.6)
        ctx.beginPath()
        for (i, p) in pts.enumerated() { let q = CGPoint(x: p.x - nm[i].x * r(i) * 0.75, y: p.y - nm[i].y * r(i) * 0.75); if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) } }
        ctx.strokePath()
        if belly {
            let bp = pts.enumerated().map { (i, p) in CGPoint(x: p.x + nm[i].x * r(i) * bellyOff, y: p.y + nm[i].y * r(i) * bellyOff) }
            let bu = union(bp) { r($0) * 0.66 }
            ctx.saveGState(); ctx.setStrokeColor(ink); ctx.setLineWidth(3); ctx.addPath(bu); ctx.strokePath(); ctx.restoreGState()
            fillV(ctx, bu, bellyTop, bellyBot)
            ctx.saveGState(); ctx.addPath(bu); ctx.clip()
            ctx.setStrokeColor(ink); ctx.setLineWidth(1.6)
            var i = 2
            while i < n - 1 {
                let p = bp[i], q = nm[i], rr = r(i) * 0.8
                ctx.beginPath(); ctx.move(to: CGPoint(x: p.x - q.x * rr, y: p.y - q.y * rr))
                ctx.addQuadCurve(to: CGPoint(x: p.x + q.x * rr, y: p.y + q.y * rr), control: CGPoint(x: p.x - q.y * 1.6, y: p.y + q.x * 1.6))
                ctx.strokePath()
                i += plateStep
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    // 脖子 + 身子：从头底下垂直往下，到地面转向左边（腹甲朝前）
    static let neckPts: [CGPoint] = (0...36).map { bez(CGPoint(x: 80, y: 66), CGPoint(x: 80, y: 98), CGPoint(x: 74, y: 110), CGPoint(x: 46, y: 109), CGFloat($0) / 36) }
    static let bodyRect = CGRect(x: 26, y: 48, width: 76, height: 76)
    static let bodyPivot = CGPoint(x: 70, y: 114)
    static func body(_ ctx: CGContext) {
        serpent(ctx, neckPts, r0: 13.5, r1: 9.5, belly: true, bellyOff: 0, plateStep: 4)
    }

    /// 尾巴：接着身子往左后方翘起来，尾巴尖一簇尖鬃
    static let tailRect = CGRect(x: 0, y: 60, width: 56, height: 62)
    static let tailPivot = CGPoint(x: 46, y: 108)
    static func tail(_ ctx: CGContext) {
        let pts = (0...26).map { bez(CGPoint(x: 48, y: 109), CGPoint(x: 26, y: 114), CGPoint(x: 9, y: 102), CGPoint(x: 15, y: 80), CGFloat($0) / 26) }
        let e = pts[pts.count - 1]
        for (dx, dy, w) in [(-9.0, -13.0, 3.8), (1.0, -16.0, 4.0), (9.0, -11.0, 3.4)] as [(CGFloat, CGFloat, CGFloat)] {
            spike(ctx, CGPoint(x: e.x, y: e.y + 2), CGPoint(x: e.x + dx, y: e.y + dy), w, bodyTop, bodyBot, lw: 2)
        }
        serpent(ctx, pts, r0: 9.5, r1: 3.6, belly: false)
    }

    /// 背鳍：身子拐弯处背上一排尖鳍（会跟着动作抖）
    static let wingRect = CGRect(x: 26, y: 78, width: 66, height: 30)
    static let wingPivot = CGPoint(x: 60, y: 104)
    static func wing(_ ctx: CGContext) {
        for (b, tip, w) in [(CGPoint(x: 40, y: 100), CGPoint(x: 34, y: 86), 4.6), (CGPoint(x: 52, y: 99), CGPoint(x: 49, y: 84), 4.8),
                            (CGPoint(x: 64, y: 97), CGPoint(x: 65, y: 83), 4.6), (CGPoint(x: 90, y: 86), CGPoint(x: 100, y: 79), 4.2),
                            (CGPoint(x: 92, y: 98), CGPoint(x: 102, y: 94), 3.8)] as [(CGPoint, CGPoint, CGFloat)] {
            spike(ctx, b, tip, w, bodyTop, bodyBot, lw: 2)
        }
    }

    /// 脚：身子底下两只小爪
    static func footRect(back: Bool) -> CGRect { back ? CGRect(x: 26, y: 104, width: 22, height: 16) : CGRect(x: 52, y: 106, width: 24, height: 16) }
    static func footPivot(back: Bool) -> CGPoint { back ? CGPoint(x: 37, y: 110) : CGPoint(x: 64, y: 112) }
    static func foot(_ ctx: CGContext, back: Bool) {
        let p = back ? ell(30, 110, 14, 7.5) : ell(56, 112, 16, 8)
        solid(ctx, p, back ? darkTop : bodyTop, back ? darkBot : bodyBot, lw: 2)
        let bb = p.boundingBox
        for k in 0..<3 {
            let x = bb.maxX - 1.8 - CGFloat(k) * 3.8, y = bb.maxY - 1.4
            dot(ctx, x, y, 1.7, c(0xF2EBC6)); ctx.setStrokeColor(ink); ctx.setLineWidth(1); ctx.strokeEllipse(in: CGRect(x: x - 1.7, y: y - 1.7, width: 3.4, height: 3.4))
        }
    }

    /// 前爪：脖子两侧各一只短小手（far 在左边、near 在右边）
    static func armRect(far: Bool) -> CGRect { far ? CGRect(x: 54, y: 82, width: 24, height: 26) : CGRect(x: 82, y: 82, width: 24, height: 26) }
    static func armPivot(far: Bool) -> CGPoint { far ? CGPoint(x: 70, y: 90) : CGPoint(x: 90, y: 90) }
    static func arm(_ ctx: CGContext, far: Bool) {
        let s = armPivot(far: far), sx: CGFloat = far ? -1 : 1
        let pts = (0...6).map { CGPoint(x: s.x + sx * 5.5 * CGFloat($0) / 6, y: s.y + 9 * CGFloat($0) / 6) }
        tube(ctx, pts, r0: 3.9, r1: 3.5, top: bodyTop, bot: bodyBot, lw: 2)
        let h = pts[pts.count - 1]
        for k in 0..<3 {
            let a = .pi / 2 + CGFloat(k - 1) * 0.65 - sx * 0.35
            let cx = h.x + cos(a) * 4.2, cy = h.y + sin(a) * 4.2
            dot(ctx, cx, cy, 1.6, c(0xF2EBC6)); ctx.setStrokeColor(ink); ctx.setLineWidth(0.9); ctx.strokeEllipse(in: CGRect(x: cx - 1.6, y: cy - 1.6, width: 3.2, height: 3.2))
        }
    }

    /// 一只角：和身体同色，根部粗、尖细，往外再往上弯成 C 字，尖端稍微往里勾
    static func horn(_ ctx: CGContext, _ pts: [CGPoint], r0: CGFloat) {
        tube(ctx, pts, r0: r0, r1: 1.2, top: hornTop, bot: hornBot, lw: 2.2)
        // 角内侧一道暗面
        let nm = normals(pts)
        ctx.saveGState(); ctx.setStrokeColor(c(0x4E4508, 0.35)); ctx.setLineWidth(1.6)
        ctx.beginPath()
        for (i, p) in pts.enumerated() where i < pts.count - 3 {
            let rr = (r0 + (1.2 - r0) * CGFloat(i) / CGFloat(pts.count - 1)) * 0.5
            let q = CGPoint(x: p.x + nm[i].x * rr, y: p.y + nm[i].y * rr)
            if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) }
        }
        ctx.strokePath(); ctx.restoreGState()
    }

    /// 一片火苗形的鬃毛 / 角：根部宽、弯着收成尖（side 控制往哪边弯）
    static func flame(_ ctx: CGContext, base: CGPoint, tip: CGPoint, width w: CGFloat, bend: CGFloat, _ top: UInt32, _ bot: UInt32, lw: CGFloat = 2.2) {
        let dx = tip.x - base.x, dy = tip.y - base.y, L = max(hypot(dx, dy), 0.001), nx = -dy / L, ny = dx / L
        let a = CGPoint(x: base.x + nx * w, y: base.y + ny * w), b = CGPoint(x: base.x - nx * w, y: base.y - ny * w)
        let m1 = CGPoint(x: base.x + dx * 0.55 + nx * (w * 0.9 + bend), y: base.y + dy * 0.55 + ny * (w * 0.9 + bend))
        let m2 = CGPoint(x: base.x + dx * 0.55 - nx * (w * 0.5 - bend), y: base.y + dy * 0.55 - ny * (w * 0.5 - bend))
        let p = CGMutablePath(); p.move(to: a); p.addQuadCurve(to: tip, control: m1); p.addQuadCurve(to: b, control: m2); p.closeSubpath()
        solid(ctx, p, top, bot, lw: lw)
        // 里侧一道暗面，让它有点厚度
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        ctx.setStrokeColor(c(0x4E4508, 0.32)); ctx.setLineWidth(w * 0.7)
        ctx.beginPath(); ctx.move(to: b); ctx.addQuadCurve(to: tip, control: m2); ctx.strokePath()
        ctx.restoreGState()
    }

    // 头：正面
    static let headRect = CGRect(x: 24, y: -14, width: 112, height: 112)
    static let headPivot = CGPoint(x: 80, y: 74)
    static let skull = ell(53, 24, 54, 44)
    static let jaw = ell(56, 47, 48, 30)
    static let snoutShape = ell(65, 46, 30, 22)
    static func head(_ ctx: CGContext) {
        // 两只角：根部很宽的月牙形，往外再往上翘，尖朝上
        flame(ctx, base: CGPoint(x: 64, y: 30), tip: CGPoint(x: 50, y: -10), width: 7.5, bend: 13, hornTop, hornBot, lw: 2.4)
        flame(ctx, base: CGPoint(x: 96, y: 30), tip: CGPoint(x: 110, y: -10), width: 7.5, bend: -13, hornTop, hornBot, lw: 2.4)
        // 后脑勺一排小背鳍
        for (b, t, w) in [(CGPoint(x: 73, y: 27), CGPoint(x: 70, y: 15), 4.0), (CGPoint(x: 80, y: 26), CGPoint(x: 80, y: 12), 4.4), (CGPoint(x: 87, y: 27), CGPoint(x: 90, y: 15), 4.0)] as [(CGPoint, CGPoint, CGFloat)] {
            spike(ctx, b, t, w, bodyTop, bodyBot, lw: 2)
        }
        // 脸两侧火苗形的鬃毛（左右对称，尖往上翘）
        let L: [(CGPoint, CGPoint, CGFloat)] = [(CGPoint(x: 58, y: 38), CGPoint(x: 39, y: 29), 6), (CGPoint(x: 57, y: 50), CGPoint(x: 36, y: 48), 6.5), (CGPoint(x: 60, y: 62), CGPoint(x: 41, y: 68), 6), (CGPoint(x: 66, y: 71), CGPoint(x: 54, y: 82), 5)]
        for (b, t, w) in L {
            flame(ctx, base: b, tip: t, width: w, bend: -4, bodyTop, bodyBot)
            flame(ctx, base: CGPoint(x: 160 - b.x, y: b.y), tip: CGPoint(x: 160 - t.x, y: t.y), width: w, bend: 4, bodyTop, bodyBot)
        }
        // 脑袋 + 下巴连成一块
        blob(ctx, [skull, jaw], bodyTop, bodyBot, lw: 2.4)
        // 额头正中一串「^」纹
        ctx.setStrokeColor(c(0x3A3306, 0.8)); ctx.setLineWidth(1.3)
        for y in [27.5, 31.5, 35.5] as [CGFloat] {
            ctx.beginPath(); ctx.move(to: CGPoint(x: 77.6, y: y + 2)); ctx.addLine(to: CGPoint(x: 80, y: y)); ctx.addLine(to: CGPoint(x: 82.4, y: y + 2)); ctx.strokePath()
        }
        // 鼻头：宽宽的一块，单独描边，上半偏亮；鼻孔是两道弯
        solid(ctx, snoutShape, 0xD0C24E, 0xA49629, lw: 2.3)
        ctx.saveGState(); ctx.addPath(snoutShape); ctx.clip(); ctx.setFillColor(c(0xFFFFFF, 0.2)); ctx.fillEllipse(in: CGRect(x: 71, y: 47.5, width: 18, height: 6)); ctx.restoreGState()
        ctx.setFillColor(ink)
        ctx.saveGState(); ctx.translateBy(x: 73.5, y: 58); ctx.rotate(by: -0.4); ctx.fillEllipse(in: CGRect(x: -2.6, y: -1.7, width: 5.2, height: 3.4)); ctx.restoreGState()
        ctx.saveGState(); ctx.translateBy(x: 86.5, y: 58); ctx.rotate(by: 0.4); ctx.fillEllipse(in: CGRect(x: -2.6, y: -1.7, width: 5.2, height: 3.4)); ctx.restoreGState()
    }

    // MARK: 眼睛：脸两侧鼓出来的两只大白眼；黑眼珠一个朝上、一个朝右上（傻呆的斗鸡眼）

    static let eyeNear = CGRect(x: 51, y: 28, width: 26, height: 25)   // 左眼
    static let eyeFar = CGRect(x: 83, y: 26.5, width: 27, height: 26)    // 右眼
    static let eyesRect = CGRect(x: 46, y: 22, width: 70, height: 36)
    static func eyeWhites(_ ctx: CGContext) {
        for r in [eyeNear, eyeFar] {
            let p = CGPath(ellipseIn: r, transform: nil)
            ctx.setFillColor(c(0xFFFFFF)); ctx.addPath(p); ctx.fillPath()
            stroke(ctx, p, ink, 2.4)
        }
    }
    static func pupilRect(near: Bool) -> CGRect { near ? eyeNear : eyeFar }
    /// 黑眼珠的位置：左眼朝上偏右，右眼朝右上
    static func pupilCenter(near: Bool) -> CGPoint {
        let r = pupilRect(near: near)
        return near ? CGPoint(x: r.midX - 3.6, y: r.midY - 3.6) : CGPoint(x: r.midX + 4.4, y: r.midY - 4.6)
    }
    static func pupil(_ ctx: CGContext, near: Bool) {
        let p = pupilCenter(near: near), rr: CGFloat = near ? 5.6 : 5.8
        dot(ctx, p.x, p.y, rr, c(0x0C0A04))
        dot(ctx, p.x - rr * 0.3, p.y - rr * 0.32, rr * 0.36, c(0xFFFFFF))
    }
    /// 眼皮：和身体同色，从上往下盖（眨眼、打盹时盖一半）
    static let lidRect = CGRect(x: 48, y: 24.5, width: 65, height: 30.5)
    static func lids(_ ctx: CGContext) {
        for r in [eyeNear, eyeFar] {
            let rr = r.insetBy(dx: -1.2, dy: -1.2)
            let p = CGPath(ellipseIn: rr, transform: nil)
            fillV(ctx, p, 0xC4B63E, 0x9A8C22)
            stroke(ctx, p, ink, 2.4)
        }
    }
    /// 咧嘴一乐时的眯眯眼
    static func happyEyes(_ ctx: CGContext) {
        for r in [eyeNear, eyeFar] {
            let p = CGPath(ellipseIn: r, transform: nil)
            fillV(ctx, p, 0xC4B63E, 0x9A8C22); stroke(ctx, p, ink, 2.4)
            ctx.setStrokeColor(ink); ctx.setLineWidth(2.6)
            ctx.beginPath(); ctx.addArc(center: CGPoint(x: r.midX, y: r.midY + 5), radius: r.width / 2 - 5, startAngle: .pi + 0.4, endAngle: -0.4, clockwise: false); ctx.strokePath()
        }
    }
    static func brow(_ ctx: CGContext, near: Bool) {
        ctx.setStrokeColor(ink); ctx.setLineWidth(2.6)
        ctx.beginPath(); ctx.move(to: CGPoint(x: 2, y: 4)); ctx.addQuadCurve(to: CGPoint(x: 14, y: 4), control: CGPoint(x: 8, y: 1)); ctx.strokePath()
    }

    // MARK: 嘴：鼻头下面一道宽嘴，嘴角两颗朝下的小獠牙；舌头单独一层

    static let mouthRect = CGRect(x: 54, y: 64, width: 52, height: 24)
    static func fangs(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint) {
        for p in [a, CGPoint(x: a.x + 5, y: a.y + 0.3), b] {
            let f = CGMutablePath(); f.move(to: CGPoint(x: p.x - 2.3, y: p.y - 0.5)); f.addLine(to: CGPoint(x: p.x + 2.3, y: p.y - 0.5)); f.addLine(to: CGPoint(x: p.x, y: p.y + 5.5)); f.closeSubpath()
            ctx.setFillColor(c(0xFFFEF6)); ctx.addPath(f); ctx.fillPath(); stroke(ctx, f, ink, 1.3)
        }
    }
    static func mouth(_ ctx: CGContext, _ kind: String) {
        ctx.setStrokeColor(ink); ctx.setLineWidth(2.2)
        func wave(_ x0: CGFloat, _ x1: CGFloat, _ sag: CGFloat) {
            ctx.beginPath(); ctx.move(to: CGPoint(x: x0, y: 71.5))
            ctx.addCurve(to: CGPoint(x: x1, y: 71.5), control1: CGPoint(x: x0 + (x1 - x0) * 0.3, y: 71.5 + sag), control2: CGPoint(x: x0 + (x1 - x0) * 0.7, y: 71.5 + sag))
            ctx.strokePath()
        }
        func open(_ x0: CGFloat, _ x1: CGFloat, _ depth: CGFloat) {
            let p = CGMutablePath(); p.move(to: CGPoint(x: x0, y: 71)); p.addQuadCurve(to: CGPoint(x: x1, y: 71), control: CGPoint(x: (x0 + x1) / 2, y: 73))
            p.addQuadCurve(to: CGPoint(x: x0, y: 71), control: CGPoint(x: (x0 + x1) / 2, y: 71 + depth))
            ctx.setFillColor(c(0x4A1410)); ctx.addPath(p); ctx.fillPath(); stroke(ctx, p, ink, 2)
        }
        switch kind {
        case "smile": wave(60, 100, 4.5); fangs(ctx, CGPoint(x: 64, y: 73), CGPoint(x: 96, y: 73))
        case "grin": open(60, 100, 15); fangs(ctx, CGPoint(x: 65, y: 73), CGPoint(x: 95, y: 73))
        case "talk": open(65, 95, 11); fangs(ctx, CGPoint(x: 69, y: 73), CGPoint(x: 91, y: 73))
        case "flat": wave(62, 98, 1); fangs(ctx, CGPoint(x: 65, y: 72.5), CGPoint(x: 95, y: 72.5))
        case "sleep": wave(63, 97, 2.5); fangs(ctx, CGPoint(x: 66, y: 73), CGPoint(x: 94, y: 73))
        case "wobble":
            ctx.beginPath()
            for i in 0...32 { let t = CGFloat(i) / 32, x = 61 + 38 * t, y = 72 + sin(t * .pi * 5) * 1.8; if i == 0 { ctx.move(to: CGPoint(x: x, y: y)) } else { ctx.addLine(to: CGPoint(x: x, y: y)) } }
            ctx.strokePath(); fangs(ctx, CGPoint(x: 64, y: 73.5), CGPoint(x: 96, y: 73.5))
        default: break
        }
    }
    /// 舌头：橙粉色，从嘴里往右下歪着吐出来，中间一道线
    static let tongueRect = CGRect(x: 76, y: 64, width: 36, height: 36)
    static let tonguePivot = CGPoint(x: 87, y: 71)
    static func tongue(_ ctx: CGContext) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 80, y: 70))
        p.addCurve(to: CGPoint(x: 99, y: 96), control1: CGPoint(x: 80, y: 85), control2: CGPoint(x: 87, y: 98))
        p.addCurve(to: CGPoint(x: 95, y: 69), control1: CGPoint(x: 110, y: 93), control2: CGPoint(x: 106, y: 76))
        p.closeSubpath()
        solid(ctx, p, tongueTop, tongueBot, lw: 2.3)
        ctx.setStrokeColor(c(0x8E3A30, 0.85)); ctx.setLineWidth(1.4)
        ctx.beginPath(); ctx.move(to: CGPoint(x: 88, y: 73)); ctx.addQuadCurve(to: CGPoint(x: 98, y: 90), control: CGPoint(x: 90, y: 84)); ctx.strokePath()
    }

    // MARK: 配件

    /// 小键盘（AI 在跑时放在小龙面前）
    static let keyboardRect = CGRect(x: 44, y: 94, width: 72, height: 22)
    static func keyboard(_ ctx: CGContext) {
        let p = CGMutablePath(); p.move(to: CGPoint(x: 58, y: 98)); p.addLine(to: CGPoint(x: 102, y: 98)); p.addLine(to: CGPoint(x: 111, y: 113)); p.addLine(to: CGPoint(x: 49, y: 113)); p.closeSubpath()
        solid(ctx, p, 0x9AACCB, 0x5D7196, lw: 2)
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        ctx.setStrokeColor(c(0xE4EBF8, 0.7)); ctx.setLineWidth(1.1)
        for row in 0..<3 {
            let y = 101.5 + CGFloat(row) * 3.8, l = 58 - CGFloat(row) * 2.8 - 1.4, r = 102 + CGFloat(row) * 2.8 + 1.4
            for k in 0..<6 {
                let x0 = l + (r - l) * CGFloat(k) / 6 + 1.1, x1 = l + (r - l) * CGFloat(k + 1) / 6 - 1.1
                ctx.beginPath(); ctx.move(to: CGPoint(x: x0, y: y)); ctx.addLine(to: CGPoint(x: x1, y: y)); ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
    /// 一个 z（睡觉冒出来）
    static func zGlyph(_ ctx: CGContext, _ w: CGRect) {
        let p = CGMutablePath(); let l = w.minX + 2, r = w.maxX - 2, t = w.minY + 2, b = w.maxY - 2
        p.move(to: CGPoint(x: l, y: t)); p.addLine(to: CGPoint(x: r, y: t)); p.addLine(to: CGPoint(x: l, y: b)); p.addLine(to: CGPoint(x: r, y: b))
        ctx.setStrokeColor(c(0x2B270B)); ctx.setLineWidth(w.width * 0.36); ctx.addPath(p); ctx.strokePath()
        ctx.setStrokeColor(c(0xFFFBE6)); ctx.setLineWidth(w.width * 0.2); ctx.addPath(p); ctx.strokePath()
    }
    /// 红色提醒气泡里面一个感叹号
    static func bubble(_ ctx: CGContext, _ r: CGRect) {
        let p = CGMutablePath()
        p.addRoundedRect(in: CGRect(x: r.minX + 1.5, y: r.minY + 1.5, width: r.width - 3, height: r.height - 9), cornerWidth: 8, cornerHeight: 8)
        p.move(to: CGPoint(x: r.minX + 5, y: r.maxY - 8)); p.addLine(to: CGPoint(x: r.minX + 3, y: r.maxY - 1.5)); p.addLine(to: CGPoint(x: r.minX + 11, y: r.maxY - 8)); p.closeSubpath()
        fillV(ctx, p, 0xFFE38A, 0xFFB43A); stroke(ctx, p, c(0x8A3F05), 1.8)
        ctx.setFillColor(c(0xC2410C))
        ctx.addPath(CGPath(roundedRect: CGRect(x: r.midX - 1.8, y: r.minY + 5, width: 3.6, height: 8), cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)); ctx.fillPath()
        ctx.fillEllipse(in: CGRect(x: r.midX - 2, y: r.minY + 15.2, width: 4, height: 4))
    }
    /// 四角星（开心时迸出来）
    static func star(_ ctx: CGContext, _ r: CGRect, _ color: UInt32) {
        let cx = r.midX, cy = r.midY, a = r.width / 2, b = r.width * 0.16
        let p = CGMutablePath()
        for i in 0..<8 {
            let ang = CGFloat(i) * .pi / 4 - .pi / 2, rad = i % 2 == 0 ? a : b
            let pt = CGPoint(x: cx + cos(ang) * rad, y: cy + sin(ang) * rad)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        ctx.setFillColor(c(color)); ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor(c(0xFFFFFF, 0.9)); ctx.setLineWidth(0.8); ctx.addPath(p); ctx.strokePath()
    }
    static func sweat(_ ctx: CGContext, _ r: CGRect) {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.midX, y: r.minY + 1)); p.addQuadCurve(to: CGPoint(x: r.maxX - 1.5, y: r.maxY - 5), control: CGPoint(x: r.midX + 2, y: r.minY + 8))
        p.addQuadCurve(to: CGPoint(x: r.minX + 1.5, y: r.maxY - 5), control: CGPoint(x: r.midX, y: r.maxY + 2)); p.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY + 1), control: CGPoint(x: r.midX - 2, y: r.minY + 8))
        fillV(ctx, p, 0xBDEBFF, 0x4BB5F0); stroke(ctx, p, c(0x1E6FA8), 1.4)
    }
    /// 思考时绕圈的小点
    static func orbitDot(_ ctx: CGContext, _ r: CGRect, _ color: UInt32) {
        ctx.setFillColor(c(color)); ctx.fillEllipse(in: r)
        ctx.setStrokeColor(c(0xFFFFFF, 0.8)); ctx.setLineWidth(1); ctx.strokeEllipse(in: r.insetBy(dx: 0.5, dy: 0.5))
    }
    static func shadow(_ ctx: CGContext, _ r: CGRect) {
        let g = CGGradient(colorsSpace: cs, colors: [c(0x1B0B3F, 0.38), c(0x1B0B3F, 0)] as CFArray, locations: [0, 1])!
        ctx.saveGState(); ctx.translateBy(x: r.midX, y: r.midY); ctx.scaleBy(x: 1, y: r.height / r.width)
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r.width / 2, options: [])
        ctx.restoreGState()
    }

    // MARK: 尾尖垂下的一串「数字珠」
    // 尾巴尖垂下一根细绳，红珠（有几件事等你处理）、绿珠（AI 正在做几件事）一前一后穿在绳上，末端一个结加一小撮金穗子。
    // 和小龙一样粗黑描边、平涂上色，数字白字黑边。

    static let tailTip = CGPoint(x: 15, y: 81)       // 绳子系在尾巴尖上的那一点
    static func numFont(_ s: CGFloat) -> NSFont {
        let f = NSFont.systemFont(ofSize: s, weight: .heavy)
        if let d = f.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: s) { return r }
        return f
    }
    static func countText(_ n: Int) -> String { n > 99 ? "99+" : "\(n)" }
    static let numSize: CGFloat = 9.5
    static func numWidth(_ t: String) -> CGFloat { ceil((t as NSString).size(withAttributes: [.font: numFont(numSize)]).width) }
    /// 在 center 处画一个白字黑边的数字
    static func drawNumber(_ ctx: CGContext, _ t: String, center: CGPoint) {
        let f = numFont(numSize), w = numWidth(t)
        let at = CGPoint(x: center.x - w / 2, y: center.y + f.capHeight / 2 - f.ascender)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let s = t as NSString
        s.draw(at: at, withAttributes: [.font: f, .foregroundColor: NSColor(cgColor: ink)!, .strokeColor: NSColor(cgColor: ink)!, .strokeWidth: 32])
        s.draw(at: at, withAttributes: [.font: f, .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
    }

    /// 一颗珠子画好的样子：图、图的大小、珠身中心在图里的位置（向下为正）、珠身本身的高度
    struct Bead { let image: CGImage; let size: CGSize; let center: CGPoint; let body: CGFloat }

    /// 一颗穿在绳上的圆珠：粗黑描边、上亮下深、左上一点高光、上下两个小穿孔；两位数以上拉成腰鼓形
    static func bead(_ t: String, _ top: UInt32, _ bot: UInt32, _ shade: UInt32) -> Bead {
        let d: CGFloat = 15.5, bw = max(d, numWidth(t) + 8)
        let W = bw + 4, H = d + 4
        let r = CGRect(x: 0, y: 0, width: W, height: H)
        let cx = W / 2, cy = H / 2
        let im = img(r) { ctx in
            let p = CGPath(roundedRect: CGRect(x: cx - bw / 2, y: cy - d / 2, width: bw, height: d), cornerWidth: d / 2, cornerHeight: d / 2, transform: nil)
            ctx.saveGState(); ctx.setStrokeColor(ink); ctx.setLineWidth(4); ctx.addPath(p); ctx.strokePath(); ctx.restoreGState()
            fillV(ctx, p, top, bot)
            crescent(ctx, p, dx: -1.8, dy: -2.2, c(shade, 0.35))
            ctx.saveGState(); ctx.addPath(p); ctx.clip()
            ctx.setFillColor(c(0xFFFFFF, 0.6)); ctx.fillEllipse(in: CGRect(x: cx - bw / 2 + 2.8, y: cy - d / 2 + 2.2, width: 4.6, height: 3))
            ctx.restoreGState()
            drawNumber(ctx, t, center: CGPoint(x: cx, y: cy + 0.2))
        }
        return Bead(image: im, size: r.size, center: CGPoint(x: cx, y: cy), body: d)
    }
    static func redBead(_ t: String) -> Bead { bead(t, 0xF4563F, 0xB71C1C, 0x5A0A0A) }
    static func greenBead(_ t: String) -> Bead { bead(t, 0x5ED68E, 0x15834C, 0x0B4F2C) }

    /// 绳子：从顶上（系在尾尖）一直垂到 length 处，末端打个结、挂一小撮金穗子。返回图和图的宽高（绳子在正中）
    static func cord(length L: CGFloat) -> (CGImage, CGSize) {
        let W: CGFloat = 14, H = L + 9
        let r = CGRect(x: 0, y: 0, width: W, height: H)
        let cx = W / 2
        let im = img(r) { ctx in
            // 穗子：几缕从结往下散开
            let strands: [CGFloat] = [-2.6, -0.9, 0.9, 2.6]
            for (col, lw) in [(ink, 2.6), (c(0xF5C542), 1.1)] as [(CGColor, CGFloat)] {
                ctx.setStrokeColor(col); ctx.setLineWidth(lw)
                for dx in strands { ctx.beginPath(); ctx.move(to: CGPoint(x: cx, y: L + 1.5)); ctx.addQuadCurve(to: CGPoint(x: cx + dx * 1.15, y: L + 7.4), control: CGPoint(x: cx + dx * 0.4, y: L + 4.2)); ctx.strokePath() }
            }
            // 绳子：深色描边里一道中国红
            ctx.setStrokeColor(ink); ctx.setLineWidth(3.0)
            ctx.beginPath(); ctx.move(to: CGPoint(x: cx, y: 0.8)); ctx.addLine(to: CGPoint(x: cx, y: L)); ctx.strokePath()
            ctx.setStrokeColor(c(0xE0483A)); ctx.setLineWidth(1.3)
            ctx.beginPath(); ctx.move(to: CGPoint(x: cx, y: 1.4)); ctx.addLine(to: CGPoint(x: cx, y: L)); ctx.strokePath()
            // 结
            let k = CGPath(ellipseIn: CGRect(x: cx - 2.6, y: L - 1.6, width: 5.2, height: 4.4), transform: nil)
            solid(ctx, k, 0xFFD966, 0xD99A1E, lw: 1.4)
        }
        return (im, r.size)
    }

    /// 珠子出现时一闪的柔光
    static func glow(_ r: CGRect, _ color: UInt32) -> CGImage {
        img(r) { ctx in
            let g = CGGradient(colorsSpace: cs, colors: [c(color, 0.85), c(color, 0)] as CFArray, locations: [0.35, 1])!
            let ctr = CGPoint(x: r.midX, y: r.midY)
            ctx.drawRadialGradient(g, startCenter: ctr, startRadius: 0, endCenter: ctr, endRadius: r.width / 2, options: [])
        }
    }

    /// 把整条小龙静态画到一个 context 里（设计坐标）
    static func drawWhole(_ ctx: CGContext, happy: Bool) {
        tail(ctx); wing(ctx); foot(ctx, back: true); body(ctx); foot(ctx, back: false); arm(ctx, far: true); arm(ctx, far: false)
        drawHead(ctx)
    }
    /// 只画龙头（角、鬃毛、眼睛、鼻头、嘴、舌头）。应用图标用
    static func drawHead(_ ctx: CGContext) {
        head(ctx); eyeWhites(ctx)
        pupil(ctx, near: true); pupil(ctx, near: false)
        mouth(ctx, "smile"); tongue(ctx)
    }
}
