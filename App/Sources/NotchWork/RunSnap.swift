import AppKit
import SwiftUI

/// 调试用：NOTCH_RUN_SNAP=输出目录 时不弹任何窗口：先把真实扫描结果打印出来，再在屏幕外把「进行中」的列表和详情渲染成图，然后退出。
/// 只读，不会写任何工具的记录。
@MainActor
enum RunSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        let t0 = Date()
        let real = RunningReader.scan()
        print("[runsnap] 真实扫描 \(real.count) 个，用时 \(String(format: "%.2f", Date().timeIntervalSince(t0))) 秒")
        for r in real {
            print("  \(r.tool) | \(r.title) | \(r.project) | 已跑 \(runElapsed(r.since))")
            if !r.taskId.isEmpty { print("    Orca 派工：任务号 \(r.taskId) | 来自：\(r.parentName.isEmpty ? "（没查到）" : r.parentName) | 父会话编号 \(r.parentChat.isEmpty ? "-" : r.parentChat)") }
            let ms = RunningReader.userMessages(r)
            print("    我发的消息 \(ms.count) 条，最新一条开头：\(ms.first?.text.prefix(60) ?? "-")")
        }
        RunningStore.shared.start()

        func shot(_ model: NotchModel, _ w: CGFloat, _ h: CGFloat, _ name: String) {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            let host = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).frame(width: w, height: h)
                .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            win.contentView = host
            win.alphaValue = 0
            win.orderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
                }
                win.orderOut(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let m1 = NotchModel(); m1.tab = 3
            shot(m1, 440, 460, "run-list.png")
            let items = RunningStore.shared.items
            if let it = items.first(where: { !$0.parentName.isEmpty }) ?? items.first {
                RunningStore.shared.loadMessages(it)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let m2 = NotchModel(); m2.tab = 3; m2.detail = "run:" + it.id
                    shot(m2, 440, 460, "run-detail.png")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { print("[runsnap] done"); done() }
                }
            } else { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { print("[runsnap] done（没有在跑的）"); done() } }
        }
    }
}
