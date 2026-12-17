import AppKit
import SwiftUI

/// 客户端「字体大小」核对：NOTCH_CLIENTSCALE_TEST=<截图目录>（目录写 1 就只核对不截图）。
/// 不动键盘鼠标：客户端窗口全透明、不接鼠标、不切前台。按标准 → 大 → 特大挨个改设置（和设置页改的是同一个值），
/// 查：没选过时默认是「大」；改了马上按新比例重画；窗口最小尺寸跟着变，比新最小尺寸小的窗口自动放大到刚好够；
/// 每一档在最小窗口下把每个页面截一张图，方便看挤不挤、截没截断。跑完把设置和窗口位置还原。
@MainActor
enum ClientScaleTest {
    static func run(_ out: String, _ finish: @escaping (Int32) -> Void) {
        var fails = 0
        func check(_ ok: Bool, _ name: String) { print((ok ? "通过 " : "失败 ") + name); if !ok { fails += 1 } }
        let d = UserDefaults.standard
        let keepScale = d.string(forKey: ClientScale.key), keepFrame = d.string(forKey: ClientWindowController.frameKey)
        func done() {
            if let k = keepScale { d.set(k, forKey: ClientScale.key) } else { d.removeObject(forKey: ClientScale.key) }
            if let k = keepFrame { d.set(k, forKey: ClientWindowController.frameKey) } else { d.removeObject(forKey: ClientWindowController.frameKey) }
            print(fails == 0 ? "字体大小核对全部通过" : "字体大小核对有 \(fails) 项没过")
            finish(fails == 0 ? 0 : 1)
        }

        d.removeObject(forKey: ClientScale.key)
        check(ClientScale.current == .large && ClientScale.k == 1.15, "没选过：默认「大」（比以前大一档，1.15 倍）")
        check(cz(13) == 15 && cz(11) == 12.5, "「大」档：正文 13→15，小字 11→12.5（取到半点）")

        // 从「标准」档、以前的最小窗口开始，往大了改
        d.set(ClientScale.standard.rawValue, forKey: ClientScale.key)
        check(cz(13) == 13 && ClientWindowController.minSize == NSSize(width: 860, height: 560), "「标准」档就是以前的大小")
        guard let vf = NSScreen.main?.visibleFrame else { print("没有屏幕，跳过真窗口核对"); done(); return }
        let start = NSRect(x: vf.minX + 40, y: vf.maxY - 40 - 588, width: 860, height: 588)  // 内容区 860×560（标题栏 28）
        d.set(NSStringFromRect(start), forKey: ClientWindowController.frameKey)
        let nav = ClientNav()
        let c = ClientWindowController { AnyView(ClientRoot(nav: nav)) }
        c.activates = false
        c.prepare = { w in w.alphaValue = 0; w.ignoresMouseEvents = true }
        c.show()
        guard let w = c.window else { check(false, "窗口建出来"); done(); return }

        let shoot = out != "1"
        if shoot { try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
        let levels = ClientScale.allCases
        var li = 0, pi = 0
        let pages = Page.allCases
        func snap(_ name: String) {
            guard shoot, let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.layoutSubtreeIfNeeded(); v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (out as NSString).appendingPathComponent(name + ".png")))
        }
        func nextPage() {
            if pi < pages.count {
                let p = pages[pi]; pi += 1
                nav.page = p
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { snap("\(levels[li].rawValue)-\(p.rawValue)"); nextPage() }
                return
            }
            li += 1; pi = 0
            nextLevel()
        }
        func nextLevel() {
            guard li < levels.count else {
                // 最后再按默认大小截一张「全部对话」表格，看列宽能不能跟着窗口变宽
                let def = ClientWindowController.defaultSize
                w.setFrame(w.frameRect(forContentRect: NSRect(origin: w.frame.origin, size: def)), display: true)
                nav.page = .all
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    snap("默认大小-全部对话")
                    c.window?.close()   // 顺带让窗口控制器活到最后（它没被别人拿着）
                    done()
                }
                return
            }
            let lv = levels[li]
            d.set(lv.rawValue, forKey: ClientScale.key)   // 设置页改的就是这个值
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let min = ClientWindowController.minSize
                let content = w.contentRect(forFrameRect: w.frame).size
                check(w.contentMinSize == min, "「\(lv.label)」档：窗口最小尺寸跟着变成 \(Int(min.width))×\(Int(min.height))")
                check(content.width >= min.width - 0.5 && content.height >= min.height - 0.5, "「\(lv.label)」档：窗口不比最小尺寸小（现在 \(Int(content.width))×\(Int(content.height))）")
                check(abs(w.frame.maxY - start.maxY) < 1 && abs(w.frame.minX - start.minX) < 1, "「\(lv.label)」档：放大窗口时左上角不动")
                nextPage()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: nextLevel)
    }
}
