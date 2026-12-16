import AppKit
import SwiftUI

/// 「对话」页签简化后的无界面核对：NOTCH_CONV_SNAP=目录。
/// 先用几条造出来的对话核对「等你」的判定，再在屏幕外打开弹窗，截对话页签的「对话」和「待测」两个小分段各一张图。
/// 不动键盘鼠标，不改数据。
@MainActor
enum ConvSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var fails: [String] = []
        func check(_ ok: Bool, _ what: String) { print((ok ? "[ok] " : "[失败] ") + what); if !ok { fails.append(what) } }
        func conv(_ who: String, _ stage: String?, _ next: String, status: String = "open") -> Conv {
            Conv(id: UUID().uuidString, tool: "Kiro", session: "s", work: "示例", title: "示例", next: next, who: who, size: "small", status: status, stage: stage)
        }
        check(ConvRemind.reason(conv("me", nil, "决定用哪种方案")) == .decide, "AI 问了问题、要你决定 → 要你决定")
        check(ConvRemind.reason(conv("me", "design", "确认交互稿里第 2 步要不要保留")) == .decide, "设计阶段但有要澄清的 → 要你决定")
        check(ConvRemind.reason(conv("me", "design", "看方案，说开始实现")) == .start, "出完方案等你说开始 → 等你说开始")
        check(ConvRemind.reason(conv("me", "design", "看一下交互稿")) == .start, "设计阶段、没写要澄清的 → 等你说开始")
        check(ConvRemind.reason(conv("me", "todo", "")) == .start, "方案定了还没动手 → 等你说开始")
        check(ConvRemind.reason(conv("me", nil, "看一下结果")) == .reply, "其他轮到你回的 → 等你回复")
        check(ConvRemind.reason(conv("me", "test", "测一下新页签")) == nil, "要你测的不在对话列表（在待测小分段）")
        check(ConvRemind.reason(conv("me", nil, "测一下设置页")) == nil, "下一步以「测」开头的也不在对话列表")
        check(ConvRemind.reason(conv("ai", "dev", "等 worker 改完")) == nil, "AI 还在跑的不列")
        check(ConvRemind.reason(conv("me", nil, "决定", status: "done")) == nil, "已完成的不列")

        let s = Store.shared
        PendingStore.shared.reload()
        let shown = s.remindList(), shelved = s.shelvedList()
        print("真实数据：进行中 \(s.open.count) 个，提醒 \(shown.count) 个（要你决定 \(shown.filter { $0.why == .decide }.count)、等你说开始 \(shown.filter { $0.why == .start }.count)、等你回复 \(shown.filter { $0.why == .reply }.count)），放着的 \(shelved.count) 个，待测 \(PendingStore.shared.items.count) 件")
        for x in shown { print("  [\(x.why.label)] \(x.conv.work) · \(x.conv.title) — \(x.conv.next ?? "")") }
        check(s.remindCount == s.remindGroups().reduce(0) { $0 + $1.list.count }, "页签数字 = 列表里显示的条数")

        func host(_ tab: Int, sub: Int = 0) -> (NSWindow, NSView) {
            let m = NotchModel(); m.tab = tab; m.convSub = sub
            let w = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 690, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            let h = NSHostingView(rootView: NotchExpanded(model: m, store: s)
                .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            w.contentView = h; w.alphaValue = 0; w.orderFront(nil)
            return (w, h)
        }
        let a = host(0), b = host(0, sub: 1)
        func shot(_ v: NSView, _ name: String) {
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            shot(a.1, "1-对话页签.png")
            shot(b.1, "2-对话页签的待测.png")
            _ = a.0; _ = b.0
            print(fails.isEmpty ? "[conv] 全部通过" : "[conv] 失败 \(fails.count) 项")
            done()
        }
    }
}
