import AppKit
import SwiftUI

/// 性能核对：NOTCH_PERF_TEST=1 时在屏幕外打开客户端窗口和小龙弹窗，挨个切菜单 / 页签，
/// 记下每次切换主线程花的时间、切换后 2 秒内整个进程用掉的 CPU 时间、后台查「能不能回复」的次数，然后退出。
/// 不显示任何窗口，不动键盘鼠标；数据只读（建议配合 NOTCH_HOME 指到一份拷贝）。
@MainActor
enum PerfTest {
    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    struct Row { var name: String; var ms: Double; var cpu: Double; var lookups: Int }

    static func run(done: @escaping () -> Void) {
        // 后台扫描「在跑的会话」：第一次是冷的，后面几次是平时每 5 / 30 秒一次的样子
        for i in 1...3 {
            let t = CFAbsoluteTimeGetCurrent(), c = cpuSeconds()
            let n = RunningReader.scan().count
            print(String(format: "[perf] 扫描在跑的会话 第 %d 次：%.0f ms（CPU %.0f ms），%d 个", i, (CFAbsoluteTimeGetCurrent() - t) * 1000, (cpuSeconds() - c) * 1000, n))
        }
        let nav = ClientNav()
        let cw = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 1000, height: 660), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let chost = NSHostingView(rootView: ClientRoot(nav: nav))
        cw.contentView = chost
        cw.alphaValue = 0
        cw.orderFront(nil)

        let model = NotchModel()
        let pw = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 690, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        pw.appearance = NSAppearance(named: .darkAqua)
        let phost = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared).environment(\.colorScheme, .dark))
        pw.contentView = phost
        pw.alphaValue = 0
        pw.orderFront(nil)

        var steps: [(String, () -> Void, NSView)] = []
        let pages = Page.allCases
        for round in 1...2 {
            for p in pages { steps.append(("客户端 \(p.rawValue)" + (round == 2 ? "（再次）" : ""), { nav.page = p }, chost)) }
        }
        let tabs: [(Int, String)] = [(6, "助手"), (2, "AI 待办"), (7, "工作项"), (1, "备忘"), (0, "对话"), (4, "动作")]
        for round in 1...2 {
            for (t, n) in tabs { steps.append(("弹窗 \(n)" + (round == 2 ? "（再次）" : ""), { model.tab = t }, phost)) }
        }

        var rows: [Row] = []
        let settle = Double(ProcessInfo.processInfo.environment["NOTCH_PERF_SETTLE"] ?? "2") ?? 2
        func step(_ i: Int) {
            guard i < steps.count else {
                print(String(format: "%-26@ %10@ %12@ %8@", "切换" as NSString, "主线程毫秒" as NSString, "之后CPU毫秒" as NSString, "后台查询" as NSString))
                for r in rows { print("\(r.name.padding(toLength: 22, withPad: "　", startingAt: 0))  \(String(format: "%8.1f", r.ms))  \(String(format: "%10.1f", r.cpu))  \(r.lookups)") }
                let c = rows.filter { $0.name.hasPrefix("客户端") }, p = rows.filter { $0.name.hasPrefix("弹窗") }
                func avg(_ l: [Row], _ k: KeyPath<Row, Double>) -> Double { l.isEmpty ? 0 : l.map { $0[keyPath: k] }.reduce(0, +) / Double(l.count) }
                print(String(format: "[perf] 客户端平均 主线程 %.1f ms / 切换后 CPU %.1f ms；弹窗平均 主线程 %.1f ms / 切换后 CPU %.1f ms；后台查询共 %d 次",
                             avg(c, \.ms), avg(c, \.cpu), avg(p, \.ms), avg(p, \.cpu), ReplyStore.lookupCount))
                done(); return
            }
            let (name, act, host) = steps[i]
            let l0 = ReplyStore.lookupCount
            let c0 = cpuSeconds()
            let t0 = CFAbsoluteTimeGetCurrent()
            act()
            host.layoutSubtreeIfNeeded()
            host.window?.displayIfNeeded()
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                rows.append(Row(name: name, ms: ms, cpu: (cpuSeconds() - c0) * 1000, lookups: ReplyStore.lookupCount - l0))
                // NOTCH_PERF_SHOTS=目录：顺手把每一页离屏截一张图，核对样子
                if let dir = ProcessInfo.processInfo.environment["NOTCH_PERF_SHOTS"], !name.contains("再次") {
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        let f = String(format: "%02d-", i) + name.replacingOccurrences(of: " ", with: "-") + ".png"
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(f)))
                    }
                }
                step(i + 1)
            }
        }
        // 先等首屏和后台查询都落定
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { step(0) }
    }
}
