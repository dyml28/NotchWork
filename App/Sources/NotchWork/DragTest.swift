import AppKit

/// 核对用：NOTCH_DRAG_TEST=1 启动时，不碰真实鼠标，直接给小龙送模拟的按下 / 移动 / 松开，
/// 检查「点击弹面板、拖动不弹面板、拖动时窗口跟着鼠标走」，打印结果后退出
@MainActor
enum DragTest {
    static func run(_ done: @escaping () -> Void) {
        let w = FloatPanel(size: DragonView.size)
        let v = DragonView(frame: NSRect(origin: .zero, size: DragonView.size))
        w.contentView = v
        var clicks = 0, starts = 0, ends = 0
        v.onClick = { clicks += 1 }
        v.onDragStart = { starts += 1 }
        v.onDragEnd = { ends += 1 }
        var mouse = NSPoint(x: 500, y: 500)
        let saved = DragonView.mouseLocation
        DragonView.mouseLocation = { mouse }
        func ev(_ t: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: 0,
                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var fails = 0
        func check(_ name: String, _ ok: Bool) { print((ok ? "通过 " : "失败 ") + name); if !ok { fails += 1 } }
        func gesture(_ moves: [CGVector]) {
            v.mouseDown(with: ev(.leftMouseDown))
            let start = mouse
            for m in moves { mouse = NSPoint(x: start.x + m.dx, y: start.y + m.dy); v.mouseDragged(with: ev(.leftMouseDragged)) }
            v.mouseUp(with: ev(.leftMouseUp))
        }
        func reset() { clicks = 0; starts = 0; ends = 0 }

        w.setFrameOrigin(NSPoint(x: 100, y: 100))
        gesture([])
        check("纯点击：弹面板一次，不算拖动", clicks == 1 && starts == 0 && ends == 0 && w.frame.origin == NSPoint(x: 100, y: 100))

        reset()
        gesture([CGVector(dx: 1, dy: 1), CGVector(dx: 2, dy: -1)])
        check("手抖 2 像素：仍算点击，窗口不动", clicks == 1 && starts == 0 && w.frame.origin == NSPoint(x: 100, y: 100))

        reset()
        v.mouseDown(with: ev(.leftMouseDown))
        let s = mouse
        mouse = NSPoint(x: s.x + 5, y: s.y); v.mouseDragged(with: ev(.leftMouseDragged))
        check("移动 5 像素：马上开始拖，窗口跟上", starts == 1 && w.frame.origin == NSPoint(x: 105, y: 100))
        mouse = NSPoint(x: s.x + 80, y: s.y - 30); v.mouseDragged(with: ev(.leftMouseDragged))
        check("继续拖：窗口位移和鼠标一致", w.frame.origin == NSPoint(x: 180, y: 70) && starts == 1)
        mouse = NSPoint(x: s.x + 2, y: s.y); v.mouseDragged(with: ev(.leftMouseDragged))
        check("拖回起点附近：还是拖动，不会变回点击", w.frame.origin == NSPoint(x: 102, y: 100))
        mouse = NSPoint(x: s.x + 80, y: s.y - 30); v.mouseDragged(with: ev(.leftMouseDragged))
        v.mouseUp(with: ev(.leftMouseUp))
        check("拖完松手：不弹面板，保存位置一次", clicks == 0 && ends == 1 && w.frame.origin == NSPoint(x: 180, y: 70))

        reset()
        gesture([])
        check("拖完再点一下：照常弹面板", clicks == 1 && starts == 0 && ends == 0)

        reset()
        gesture([CGVector(dx: -10, dy: 10), CGVector(dx: -50, dy: 40)])
        check("第二次拖动：从新位置接着走", clicks == 0 && starts == 1 && ends == 1 && w.frame.origin == NSPoint(x: 130, y: 110))

        DragonView.mouseLocation = saved
        onScreen(check) {
            print(fails == 0 ? "全部通过" : "有 \(fails) 项失败")
            fflush(stdout)
            done()
        }
    }

    /// 窗口在 WindowServer 里的实际位置（换成左下角为原点的坐标）
    private static func serverOrigin(_ w: NSWindow) -> NSPoint? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(w.windowNumber)) as? [[String: Any]],
              let b = info.first?[kCGWindowBounds as String] as? [String: CGFloat],
              let x = b["X"], let y = b["Y"], let h = b["Height"] else { return nil }
        return NSPoint(x: x, y: NSScreen.screens[0].frame.height - y - h)
    }

    /// 用和真实小龙一样的窗口，放到屏幕上，事件走系统派发（NSWindow.sendEvent），
    /// 事件里的「窗口内坐标」按窗口当前位置算（窗口一动它就变），核对：
    /// 窗口挪动之后位置还对；松手后位置不被还原；系统不会自己拖这个窗口
    private static func onScreen(_ check: @escaping (String, Bool) -> Void, _ finish: @escaping () -> Void) {
        let (w, v) = PetController.makePetWindow()
        var ends = 0, clicks = 0
        var stored: String? = nil
        v.onDragEnd = { ends += 1; stored = NSStringFromPoint(w.frame.origin) }
        v.onClick = { clicks += 1 }
        let start = NSPoint(x: 260, y: 240)
        w.setFrameOrigin(start)
        w.orderFrontRegardless()
        var mouse = NSPoint(x: start.x + 70, y: start.y + 60)
        let saved = DragonView.mouseLocation
        DragonView.mouseLocation = { mouse }
        func send(_ t: NSEvent.EventType) {
            let inWin = NSPoint(x: mouse.x - w.frame.origin.x, y: mouse.y - w.frame.origin.y)
            w.sendEvent(NSEvent.mouseEvent(with: t, location: inWin, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        func spin(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        spin(0.2)

        check("系统不接管拖动：视图不让按下挪窗口、窗口不可被系统拖", !v.mouseDownCanMoveWindow && !w.isMovable)

        send(.leftMouseDown)
        var path: [NSPoint] = [], allOk = true
        for i in 1...12 {
            mouse = NSPoint(x: start.x + 70 + CGFloat(i) * 25, y: start.y + 60 + CGFloat(i) * 8)
            send(.leftMouseDragged)
            spin(0.02)
            let want = NSPoint(x: start.x + CGFloat(i) * 25, y: start.y + CGFloat(i) * 8)
            path.append(w.frame.origin)
            if w.frame.origin != want || serverOrigin(w) != want { allOk = false }
        }
        check("窗口挪动后坐标还对：每一步窗口都在按下位置 + 鼠标位移处，没有跳回原点附近", allOk && path.allSatisfy { $0.x > 200 && $0.y > 200 })
        let final = NSPoint(x: start.x + 300, y: start.y + 96)
        send(.leftMouseUp)
        spin(0.6)
        check("松手后位置不被还原：半秒后窗口仍在松手处（应用里和屏幕上一致）", w.frame.origin == final && serverOrigin(w) == final)
        check("松手后保存的就是松手处", ends == 1 && clicks == 0 && stored == NSStringFromPoint(final))
        let vfs = NSScreen.screens.map(\.visibleFrame)
        check("下次恢复位置用刚存的位置，不回右下角",
              PetController.restoredOrigin(saved: stored, visibleFrames: vfs, main: NSScreen.main?.visibleFrame) == final)
        check("存的位置已不在任何屏幕上时才回右下角",
              PetController.restoredOrigin(saved: NSStringFromPoint(NSPoint(x: -9000, y: -9000)), visibleFrames: vfs, main: vfs.first)
                == NSPoint(x: vfs[0].maxX - DragonView.size.width - 16, y: vfs[0].minY + 16))

        DragonView.mouseLocation = saved
        w.orderOut(nil)
        finish()
    }
}
