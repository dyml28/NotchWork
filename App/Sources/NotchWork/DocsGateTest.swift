import AppKit
import SwiftUI

/// 测试「等文稿授权」：
///   NOTCH_RUNTIME_TEST=docsgate：用假的试读核对：很快读完不显示等待；读得慢先显示等待再接着启动；没权限的目录判成被拒绝。
///   NOTCH_DOCSGATE_SNAP=目录：把等待时的提示框渲染成图（屏幕外）。
@MainActor
enum DocsGateTest {
    static func unit() async {
        func check(_ n: String, _ ok: Bool, _ d: String = "") { RuntimeTest.check(n, ok, d) }
        print("[docsgate] 已经允许过（读得很快）")
        var waited = false, readyR: DocsGate.Result? = nil
        DocsGate.run(quick: 0.5, probe: { .ok }, waiting: { waited = true }, ready: { readyR = $0 })
        _ = await Hub.wait(3) { readyR != nil }
        try? await Task.sleep(nanoseconds: 700_000_000)
        check("马上就能启动", readyR == .ok)
        check("不显示等待提示", !waited)

        print("[docsgate] 系统在问（试读停住 1.5 秒）")
        waited = false; readyR = nil
        var waitedBeforeReady = false
        DocsGate.run(quick: 0.3, probe: { Thread.sleep(forTimeInterval: 1.5); return .ok },
                     waiting: { waited = true; waitedBeforeReady = readyR == nil }, ready: { readyR = $0 })
        let t0 = Date()
        _ = await Hub.wait(1) { waited }
        check("等待时主线程没卡住，先显示小龙和提示", waited && waitedBeforeReady && Date().timeIntervalSince(t0) < 1.2)
        _ = await Hub.wait(4) { readyR != nil }
        check("点完允许后接着启动", readyR == .ok)

        print("[docsgate] 被拒绝")
        let d = NSTemporaryDirectory() + "nw-docsgate-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        chmod(d, 0)
        let r = DocsGate.probe(d)
        chmod(d, 0o755); try? FileManager.default.removeItem(atPath: d)
        if case .denied = r { check("没权限判成被拒绝（照常启动，提示去系统设置）", true) } else { check("没权限判成被拒绝", false, "\(r)") }
        check("能读的目录判成可以", DocsGate.probe(NSTemporaryDirectory()) == .ok)
        check("测试数据目录不在文稿里时不用等", !DocsGate.needed)
    }

    static func snap(_ dir: String, done: @escaping () -> Void) {
        let host = NSHostingView(rootView: DocsWaitTip().padding(10).frame(width: 320, height: 112).background(Color(white: 0.25)))
        host.frame = NSRect(x: 0, y: 0, width: 320, height: 112)
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 320, height: 112), styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let p = (dir as NSString).appendingPathComponent("docs-wait.png")
                do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p)); print("[docsgate] 截图 \(p)") }
                catch { print("[docsgate] 截图没存成：\(error)") }
            }
            done()
        }
    }
}
