import AppKit
import SwiftUI

/// 右键「引用到对话」的无界面核对：NOTCH_QUOTE_SNAP=目录。
/// 在屏幕外打开弹窗，停在 AI 待办页签，加两条引用，截一张悬浮框的图；再截一张助手页签里带引用的主人消息；
/// 打印交给总管的说明，检查去重、去掉一条、收起清空。不发给 AI，不动键盘鼠标，不改数据。
@MainActor
enum QuoteSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var fails: [String] = []
        func check(_ ok: Bool, _ what: String) { print((ok ? "[ok] " : "[失败] ") + what); if !ok { fails.append(what) } }

        let todo = TodoItem(id: "orca:demo-1", source: "Orca", owner: "dymlBot", number: 178, title: "弹窗任意页右键引用到对话",
                            eventId: "e1", gist: "悬浮框要盖在列表上层还是挤在列表下面？",
                            decisions: [TodoDecision(question: "悬浮对话框放在哪？", replies: [TodoReply(label: "盖在列表上层", detail: nil, recommended: true), TodoReply(label: "挤在列表下面", detail: nil, recommended: false)])],
                            replyTarget: "chat-demo", chatTitle: "桌宠迭代", status: "需要你")
        let wi = WorkItem(id: "w1", code: "RQ-2026-000001", title: "示例需求", type: "story", typeName: "用户故事", workspace: "示例",
                          status: "开发中", statusCategory: "doing", mine: true, created: false, url: "https://example.com/RQ-2026-000001",
                          verdict: "开发中", reason: "代码已提交一部分")

        let model = NotchModel()
        model.tab = 2
        let qs = QuoteStore.shared
        qs.model = model
        qs.add(.todo(todo))
        qs.add(.workItem(wi))
        qs.add(.todo(todo))
        check(qs.quotes.count == 2, "同一条引用两次只加一张卡片（现在 \(qs.quotes.count) 张）")
        qs.text = "这两件事先做哪个？"

        let prompt = ChatQuote.prompt(qs.quotes)
        print("---- 交给总管的说明 ----\n" + prompt + "----")
        check(prompt.contains("AI 待办编号 orca:demo-1") && prompt.contains("事项 #178"), "说明里带 AI 待办的定位（事项编号、notchctl 命令）")
        check(prompt.contains("issue show --code RQ-2026-000001"), "说明里带工作项编号")
        check(!qs.quotes[0].display.contains("orca:demo-1") && !qs.quotes[0].display.contains("chat-demo"), "卡片上给主人看的内容不带内部编号")

        let pw = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 690, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        pw.appearance = NSAppearance(named: .darkAqua)
        let phost = NSHostingView(rootView: NotchExpanded(model: model, store: Store.shared)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        pw.contentView = phost
        pw.alphaValue = 0
        pw.orderFront(nil)

        var msg = AsstMsg(role: .user, text: "这两件事先做哪个？")
        msg.quotes = qs.quotes.map(\.display)
        let mw = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 640, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        mw.appearance = NSAppearance(named: .darkAqua)
        let mhost = NSHostingView(rootView: AsstRow(m: msg).padding(16).frame(width: 640, height: 300, alignment: .top)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        mw.contentView = mhost
        mw.alphaValue = 0
        mw.orderFront(nil)

        func shot(_ v: NSView, _ name: String) {
            v.layoutSubtreeIfNeeded()
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            shot(phost, "1-悬浮框.png")
            shot(mhost, "2-助手里的引用消息.png")
            check(model.tab == 2, "加引用不切页签（还在 AI 待办）")
            qs.remove(qs.quotes[1].id)
            check(qs.quotes.count == 1 && qs.isOpen, "点 × 去掉一条，剩下的还在")
            qs.close()
            check(!qs.isOpen && qs.text.isEmpty, "收起时引用和输入都清空")
            print(fails.isEmpty ? "[quote] 全部通过" : "[quote] 失败 \(fails.count) 项")
            done()
        }
    }
}
