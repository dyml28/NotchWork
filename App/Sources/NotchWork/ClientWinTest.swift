import AppKit
import SwiftUI

/// 客户端窗口核对：NOTCH_CLIENTWIN_TEST=1。不动键盘鼠标，窗口全透明、不接鼠标，跑完退出。
/// 查：记住的位置能还原、不在屏幕上就回默认、关了再开不挪、重启后还在原处、界面切页不改窗口大小、顶部拖动条在最上层。
@MainActor
enum ClientWinTest {
    static func run(_ finish: @escaping (Int32) -> Void) {
        var fails = 0
        func check(_ ok: Bool, _ name: String) { print((ok ? "通过 " : "失败 ") + name); if !ok { fails += 1 } }
        let d = UserDefaults.standard
        let keepNew = d.string(forKey: ClientWindowController.frameKey), keepOld = d.string(forKey: ClientWindowController.legacyKey)
        // 跑完把记住的位置还原成跑之前的样子
        func done(_ code: Int32) {
            if let k = keepNew { d.set(k, forKey: ClientWindowController.frameKey) } else { d.removeObject(forKey: ClientWindowController.frameKey) }
            if let k = keepOld { d.set(k, forKey: ClientWindowController.legacyKey) } else { d.removeObject(forKey: ClientWindowController.legacyKey) }
            finish(code)
        }

        // 一、算位置（两块并排的 1920×1080 屏）
        let screens = [NSRect(x: 0, y: 0, width: 1920, height: 1050), NSRect(x: 1920, y: 0, width: 1920, height: 1080)]
        let F = ClientWindowController.restoredFrame
        let saved = NSRect(x: 2300, y: 150, width: 1200, height: 720)
        check(F(NSStringFromRect(saved), screens, screens[0]) == saved, "记住的位置在第二块屏上：原处、原尺寸打开")
        let def = F(nil, screens, screens[0])
        check(def.size == ClientWindowController.defaultSize && abs(def.midX - 960) <= 1 && abs(def.midY - 525) <= 1, "没记过：主屏中间、默认大小")
        check(F(NSStringFromRect(NSRect(x: 4200, y: 100, width: 1000, height: 660)), screens, screens[0]) == def, "记住的位置已不在任何屏幕上（拔了外接屏）：回默认位置")
        check(F(NSStringFromRect(NSRect(x: 300, y: 1060, width: 1000, height: 660)), screens, screens[0]) == def, "窗口顶部跑到屏幕上沿外面、抓不到：回默认位置")
        let half = NSRect(x: -700, y: 200, width: 1000, height: 660)
        check(F(NSStringFromRect(half), screens, screens[0]) == half, "一半拖出屏幕但顶部还能抓到：照旧在那里")
        let tiny = F(NSStringFromRect(NSRect(x: 100, y: 100, width: 300, height: 200)), screens, screens[0])
        check(tiny.size == ClientWindowController.minSize && tiny.origin == NSPoint(x: 100, y: 100), "记的尺寸比最小还小：按最小尺寸")

        // 二、旧版系统存的位置接过来
        d.removeObject(forKey: ClientWindowController.frameKey)
        d.set("379 143 1197 711 0 0 1920 1050 ", forKey: ClientWindowController.legacyKey)
        check(ClientWindowController.savedString().map(NSRectFromString) == NSRect(x: 379, y: 143, width: 1197, height: 711), "升级后第一次打开：沿用旧版记住的位置")

        // 三、真窗口（透明、不接鼠标、不切前台）
        guard let vf = NSScreen.main?.visibleFrame else { print("没有屏幕，跳过真窗口核对"); done(fails == 0 ? 0 : 1); return }
        let start = NSRect(x: vf.minX + 40, y: vf.minY + 40, width: 1100, height: 700)
        d.set(NSStringFromRect(start), forKey: ClientWindowController.frameKey)
        let nav = ClientNav()
        func makeController() -> ClientWindowController {
            let c = ClientWindowController { AnyView(ClientRoot(nav: nav)) }
            c.activates = false
            c.prepare = { w in w.alphaValue = 0; w.ignoresMouseEvents = true }
            return c
        }
        let c = makeController()
        c.show()
        guard let w = c.window else { check(false, "窗口建出来"); done(1); return }
        check(w.frame == start, "打开在记住的位置和尺寸：\(NSStringFromRect(w.frame))")
        check(!w.styleMask.contains(.fullSizeContentView) && w.contentLayoutRect.maxY < w.frame.height && w.contentView?.subviews.first is NSHostingView<AnyView>,
              "用系统标准标题栏：界面从标题栏下面开始，不盖住标题栏（标题栏高 \(Int(w.frame.height - w.contentLayoutRect.maxY)) 点）")
        let pages = Page.allCases
        var i = 0
        func hasChat(_ v: NSView) -> Bool {
            v.identifier?.rawValue == "client.chat" || v.subviews.contains(where: hasChat)
        }
        func next() {
            if i > 0, let view = w.contentView {
                view.layoutSubtreeIfNeeded()
                check(hasChat(view) == (nav.page != .settings && nav.page != .conversations), "底部对话框显示范围 · " + nav.page.rawValue)
            }
            if i < pages.count { nav.page = pages[i]; i += 1; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: next); return }
            if let out = ProcessInfo.processInfo.environment["NOTCH_CLIENTWIN_SHOT"], let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                nav.page = .workItems
                v.layoutSubtreeIfNeeded(); v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            // 跨屏拖动：拖着标题栏时，系统换屏自己摆的那种只改位置的 setFrame 被挡掉
            if let cw = w as? ClientNSWindow {
                let before = w.frame
                cw.titlePressed = true
                ClientNSWindow.buttonDown = { true }
                w.setFrame(NSRect(origin: NSPoint(x: before.minX + 661, y: before.minY + 50), size: before.size), display: false, animate: false)
                check(w.frame == before, "拖着标题栏换屏：系统要把窗口摆回旧位置（+661,+50）被挡掉")
                let bigger = NSRect(x: before.minX, y: before.minY, width: before.width + 40, height: before.height)
                w.setFrame(bigger, display: false)
                check(w.frame == bigger, "拖动中改大小的（比如双击缩放）照常生效")
                w.setFrame(before, display: false)
                cw.titlePressed = false
                let moved = NSRect(origin: NSPoint(x: before.minX + 30, y: before.minY), size: before.size)
                w.setFrame(moved, display: false)
                check(w.frame == moved, "没按在标题栏上（比如拉边框、平时摆位置）：照常生效")
                ClientNSWindow.buttonDown = { NSEvent.pressedMouseButtons & 1 != 0 }
                w.setFrame(start, display: false)
            }
            // 拖动记录：开始记、松手（这里鼠标本来就没按着）写一段汇总
            let tmp = NSTemporaryDirectory() + "clientwin-trace-\(getpid()).log"
            DragTracer.file = tmp
            c.tracer?.begin()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let txt = (try? String(contentsOfFile: tmp, encoding: .utf8)) ?? ""
            check(txt.contains("按下标题栏") && txt.contains("系统窗口") && txt.contains("汇总："), "拖动记录：写下了按下时的位置、每次采样的系统窗口位置和汇总")
            try? FileManager.default.removeItem(atPath: tmp)
            check(w.frame == start && w.contentMinSize == ClientWindowController.minSize, "切遍所有页面：窗口位置、大小、最小尺寸都没被界面改动（\(NSStringFromRect(w.frame)) 最小 \(NSStringFromSize(w.contentMinSize))）")
            // 模拟拖完、改完大小（系统拖动结束会发「窗口挪了」）
            let moved = NSRect(x: start.minX + 120, y: start.minY + 30, width: 1180, height: 690)
            w.setFrame(moved, display: false)
            check(d.string(forKey: ClientWindowController.frameKey).map(NSRectFromString) == moved, "拖完 / 改完大小：马上记下新位置和尺寸")
            w.close()
            c.show()
            check(c.window === w && w.frame == moved && w.isVisible, "关了再打开：还是那个窗口，在关之前的位置")
            // 被别的窗口挡住时再点打开：只叫到前面，不挪
            c.show()
            check(w.frame == moved, "已经开着再点打开：不重置位置")
            w.close()
            // 模拟重启应用：新的窗口管理器读记住的位置
            let c2 = makeController()
            c2.show()
            check(c2.window?.frame == moved, "重启后打开：在上次关窗时的位置和尺寸")
            serverSweep(c2) { name, ok in check(ok, name) } finish: {
                c2.window?.close()
                print(fails == 0 ? "[clientwin] 全部通过" : "[clientwin] 有 \(fails) 项没通过")
                done(fails == 0 ? 0 : 1)
            }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: next)
    }

    /// 和系统拖动一样「不经过应用」地挪窗口：直接让 WindowServer 挪（私有接口，只在核对里用），
    /// 在各块屏之间来回挪几趟，看每一步系统实际摆的位置是不是就是要摆的位置
    static func serverSweep(_ c: ClientWindowController, _ check: @escaping (String, Bool) -> Void, finish: @escaping () -> Void) {
        guard let w = c.window as? ClientNSWindow, NSScreen.screens.count > 1 else { print("跳过跨屏对照：只有一块屏"); finish(); return }
        typealias ConnFn = @convention(c) () -> Int32
        typealias MoveFn = @convention(c) (Int32, UInt32, UnsafePointer<CGPoint>) -> Int32
        let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        guard let cs = dlsym(h, "SLSMainConnectionID"), let ms = dlsym(h, "SLSMoveWindow") else { print("跳过跨屏对照：没有 WindowServer 接口"); finish(); return }
        let conn = unsafeBitCast(cs, to: ConnFn.self)(), move = unsafeBitCast(ms, to: MoveFn.self)
        let H = NSScreen.screens[0].frame.height
        let y = (NSScreen.screens.map(\.visibleFrame.minY).max() ?? 0) + 100
        let lo = (NSScreen.screens.map(\.frame.minX).min() ?? 0) + 100
        let hi = (NSScreen.screens.map(\.frame.maxX).max() ?? 1920) - w.frame.width - 100
        w.setFrame(NSRect(x: lo, y: y, width: w.frame.width, height: w.frame.height), display: false)
        func sweep(guarded: Bool, _ next: @escaping (Int, Int) -> Void) {
            var path: [CGFloat] = []
            var x = lo
            for _ in 0..<2 { while x < hi { path.append(x); x += 40 }; while x > lo { path.append(x); x -= 40 } }
            ClientNSWindow.buttonDown = { guarded }
            if guarded { w.titleDown() }
            var k = 0, bad = 0, changes = 0
            var lastScreen = w.screen
            func step() {
                guard k < path.count else { next(bad, changes); return }
                let px = path[k]; k += 1
                var p = CGPoint(x: px, y: H - y - w.frame.height)
                _ = move(conn, UInt32(w.windowNumber), &p)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    if let ws = DragTracer.serverOrigin(w), abs(ws.x - px) > 2 || abs(ws.y - y) > 2 { bad += 1 }
                    if w.screen != lastScreen { changes += 1; lastScreen = w.screen }
                    step()
                }
            }
            step()
        }
        sweep(guarded: false) { bad0, _ in
            print("[clientwin] 对照：不挡时来回挪，系统实际位置被改走 \(bad0) 步")
            sweep(guarded: true) { bad1, _ in
                check("对照：不挡时换屏会被系统改走位置（\(bad0) 步），挡了以后来回跨屏每一步都在要的位置（错开 \(bad1) 步）", bad1 == 0)
                // 停在另一块屏上松手：应用记的位置和所在屏幕要跟上
                let target = CGPoint(x: hi, y: H - y - w.frame.height)
                var p = target
                _ = move(conn, UInt32(w.windowNumber), &p)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    ClientNSWindow.buttonDown = { false }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                        let ws = DragTracer.serverOrigin(w) ?? .zero
                        let scr = NSScreen.screens.first { $0.frame.contains(NSPoint(x: ws.x + w.frame.width / 2, y: ws.y + w.frame.height / 2)) }
                        check("松手后：窗口留在松手处（\(Int(ws.x)),\(Int(ws.y))），应用记的位置一致（\(Int(w.frame.minX)),\(Int(w.frame.minY))），屏幕是 \(w.screen?.localizedName ?? "?")",
                              abs(ws.x - hi) <= 2 && w.frame.origin == ws && w.screen == scr)
                        ClientNSWindow.buttonDown = { NSEvent.pressedMouseButtons & 1 != 0 }
                        finish()
                    }
                }
            }
        }
    }
}
