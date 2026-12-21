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
        check(ConvRemind.reason(conv("me", nil, "决定用哪种方案")) == .decide, "AI 问了问题、要你决定 → 要你决定")
        check(ConvRemind.reason(conv("me", "design", "确认交互稿里第 2 步要不要保留")) == .decide, "设计阶段但有要澄清的 → 要你决定")
        check(ConvRemind.reason(conv("me", "design", "看方案，说开始实现")) == .start, "出完方案等你说开始 → 等你说开始")
        check(ConvRemind.reason(conv("me", "design", "看一下交互稿")) == .start, "设计阶段、没写要澄清的 → 等你说开始")
        check(ConvRemind.reason(conv("me", "todo", "")) == .start, "方案定了还没动手 → 等你说开始")
        check(ConvRemind.reason(conv("me", nil, "看一下结果")) == .reply, "其他轮到你回的 → 等你回复")
        check(ConvRemind.reason(conv("me", nil, "测一下设置页")) == .reply, "普通下一步按等回复处理")
        check(ConvRemind.reason(conv("ai", "dev", "等 worker 改完")) == nil, "AI 还在跑的不列")
        check(ConvRemind.reason(conv("me", nil, "决定", status: "done")) == nil, "已完成的不列")

        let s = Store.shared
        func route(_ next: String, age: Double = 1) -> FollowUp? {
            FollowUp.route(conv("me", nil, next), minutes: age)
        }
        check(route("确认已解锁屏幕，让我接着启动重测") == .blocked, "明确阻塞优先")
        check(route("看三个 MR，确认后合并") == .review, "MR 审核")
        check(route("测桌面桌宠") == .test && route("开始实现") == .development, "测试和开发")
        check(route("决定先推进哪一条提升点") == nil && route("确认刷新时是整页闪还是列表数据变") == nil, "普通追问不提醒")
        check(route("请授权", age: 4320) == nil && FollowUp.route(conv("ai", nil, "请授权"), minutes: 1) == nil, "过期或 AI 在跑不提醒")
        check(FollowUp.route(conv("me", nil, "请授权", status: "done"), minutes: 1) == nil, "已完成不提醒")
        let cards = [ActionCard(id: "env", name: "准备环境"), ActionCard(id: "test", name: "跑测试")]
        check(SlashActions.matches(cards, query: SlashActions.query("/")) == cards, "斜杠列出全部动作")
        check(SlashActions.matches(cards, query: SlashActions.query("／测试")) == [cards[1]], "全角斜杠和中文过滤")
        check(SlashActions.query("/Users/me") == nil && SlashActions.query("普通/消息") == nil, "路径和普通消息正常发送")
        print("[conv] 需介入 \(s.followUps(blocked: true).count)，跟进 \(s.followUps(blocked: false).count)")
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
