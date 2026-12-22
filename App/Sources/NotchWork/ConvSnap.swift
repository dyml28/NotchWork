import AppKit
import SwiftUI

/// 对话分流和助手动作菜单核对：NOTCH_CONV_SNAP=目录。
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
        let s = Store.shared
        func blocked(_ next: String, age: Double = 1) -> Bool {
            AIBlocker.needsHelp(conv("me", nil, next), minutes: age)
        }
        check(blocked("确认已解锁屏幕，让我接着启动重测"), "明确阻塞保留在 AI 待办")
        check(!blocked("看三个 MR，确认后合并") && !blocked("测桌面桌宠") && !blocked("开始实现"), "开发、测试和 MR 跟进不进 AI 待办")
        check(!blocked("决定先推进哪一条提升点") && !blocked("无需操作，请授权"), "普通追问和无需操作不提醒")
        check(!blocked("请授权", age: 4320) && !AIBlocker.needsHelp(conv("ai", nil, "请授权"), minutes: 1), "过期或 AI 在跑不提醒")
        check(!AIBlocker.needsHelp(conv("me", nil, "请授权", status: "done"), minutes: 1), "已完成不提醒")
        check(ClientNav().page == .workItems && ClientSection.workItems.pages == [.workItems], "工作项是独立首页")
        check(["今天", "需求事项", "工作", "全部对话", "已结束"].allSatisfy { Page(rawValue: $0) == nil }, "旧页面无法通过路由进入")
        let cards = [ActionCard(id: "env", name: "准备环境"), ActionCard(id: "test", name: "跑测试")]
        check(SlashActions.matches(cards, query: SlashActions.query("/")) == cards, "斜杠列出全部动作")
        check(SlashActions.matches(cards, query: SlashActions.query("／测试")) == [cards[1]], "全角斜杠和中文过滤")
        check(SlashActions.query("/Users/me") == nil && SlashActions.query("普通/消息") == nil, "路径和普通消息正常发送")
        func host(_ tab: Int) -> (NSWindow, NSView) {
            let m = NotchModel(); m.tab = tab
            let w = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 690, height: 820), styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            let h = NSHostingView(rootView: NotchExpanded(model: m, store: s)
                .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
            w.contentView = h; w.alphaValue = 0; w.orderFront(nil)
            return (w, h)
        }
        let a = host(6)
        func editor(_ v: NSView) -> ReplyNSTextView? {
            if let tv = v as? ReplyNSTextView { return tv }
            return v.subviews.compactMap(editor).first
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let tv = editor(a.1)
            check(tv != nil, "助手输入框可用")
            tv?.insertText("/", replacementRange: NSRange(location: 0, length: 0))
        }
        func shot(_ v: NSView, _ name: String) {
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            shot(a.1, "slash.png")
            check(editor(a.1)?.onNavigate != nil, "输入 / 激活动作选择")
            _ = a.0
            print(fails.isEmpty ? "[conv] 全部通过" : "[conv] 失败 \(fails.count) 项")
            done()
        }
    }
}
