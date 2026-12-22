import SwiftUI
import AppKit

// MARK: - 弹窗里右键「引用到对话」：在当前页签底部弹出悬浮对话框，发送后切到助手页签
//
// 右键任意条目 → 加一张引用卡片到悬浮框（再右键别的就追加）→ 主人输入问题、回车 →
// 切到「助手」页签，引用 + 问题作为一条主人消息显示，交给总管走和直接在助手页签发消息一样的流程。
// 引用卡片上只给主人看有意义的内容；定位用的编号（事项、对话、工作项编号等）只写进给 AI 的说明里。

struct ChatQuote: Identifiable, Equatable {
    var id = UUID().uuidString
    /// 去重用：同一条再引用一次不重复加
    var key: String
    /// 来自哪里：AI 待办、工作项、备忘、对话……
    var kind: String
    var title: String
    /// 给主人看的几行：状态、问题、说明
    var body: String = ""
    /// 只给 AI 的定位信息（用哪个命令、哪个编号能查到这一条）
    var context: String = ""

    /// 存进消息里显示的那段（助手页签里以引用块样式显示）
    var display: String {
        let head = title.isEmpty ? kind : kind + " · " + title
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? head : head + "\n" + b
    }

    /// 交给总管的说明：引用了哪些内容、怎么定位
    static func prompt(_ qs: [ChatQuote]) -> String {
        guard !qs.isEmpty else { return "" }
        var s = "（主人引用了下面这些内容来问你，他的问题就是针对它们的。「定位」是给你查和操作用的，回答里不用复述这些编号）\n"
        for (i, q) in qs.enumerated() {
            s += "【引用\(qs.count > 1 ? "\(i + 1)" : "")】" + q.display
            if !q.context.isEmpty { s += "\n定位：" + q.context }
            s += "\n"
        }
        return s + "\n"
    }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }
}

// MARK: - 各页签条目转成引用

extension ChatQuote {
    static func todo(_ it: TodoItem, replied: [String] = [], conclusion: String? = nil) -> ChatQuote {
        var lines: [String] = []
        if !it.status.isEmpty { lines.append("状态：" + it.status) }
        for (i, d) in it.decisions.enumerated() {
            lines.append((it.decisions.count > 1 ? "问题\(i + 1)：" : "问题：") + clip(d.question, 300))
            if !d.replies.isEmpty { lines.append("选项：" + d.replies.map { $0.label + ($0.recommended ? "（推荐）" : "") }.joined(separator: " / ")) }
        }
        if !replied.isEmpty { lines.append("已回复：" + replied.joined(separator: "；")) }
        if !it.gist.isEmpty { lines.append("背景：" + clip(it.gist, 300)) }
        var ctx = "AI 待办编号 \(it.id)（notchctl todo 系列命令用）；\(it.source) 事项 #\(it.number)"
        if !it.owner.isEmpty { ctx += "（\(it.owner)）" }
        if !it.chatTitle.isEmpty { ctx += "，所在对话「\(it.chatTitle)」" }
        if !it.replyTarget.isEmpty { ctx += "，对话编号 \(it.replyTarget)" }
        if !it.summary.isEmpty { ctx += "；事项说明：" + clip(it.summary, 300) }
        if !it.doneMeans.isEmpty { ctx += "；做完的标准：" + clip(it.doneMeans, 200) }
        if let c = conclusion, !c.isEmpty { ctx += "；AI 抛出问题前最后说的：" + clip(c, 800) }
        return ChatQuote(key: "todo:" + it.id, kind: "AI 待办", title: it.title, body: lines.joined(separator: "\n"), context: ctx)
    }

    static func conv(_ c: Conv) -> ChatQuote {
        var lines: [String] = []
        lines.append((!c.isOpen ? "已结束" : c.waitingMe ? "在等我" : "AI 在跑") + (c.work.isEmpty ? "" : " · " + c.work))
        if let n = c.next, !n.isEmpty { lines.append("下一步：" + n) }
        if let i = c.item, !i.isEmpty { lines.append("需求：" + i) }
        return ChatQuote(key: "conv:" + c.id, kind: "对话", title: c.title, body: lines.joined(separator: "\n"),
                         context: "对话编号 \(c.id)（notchctl conv reply/end --id 用；\(c.tool) 会话 \(c.session)）")
    }

    static func topic(_ card: TopicCard, items: [TopicItem]) -> ChatQuote {
        var lines: [String] = []
        if !card.summary.isEmpty { lines.append(card.summary) }
        for (i, it) in items.prefix(8).enumerated() { lines.append("\(i + 1). " + it.title) }
        if items.count > 8 { lines.append("……共 \(items.count) 条") }
        let ids = items.compactMap { $0.conv?.id }
        return ChatQuote(key: "topic:" + card.id, kind: "对话主题", title: card.title,
                         body: lines.joined(separator: "\n"),
                         context: "主题卡片 notchctl conv topics" + (ids.isEmpty ? "" : "；里面的对话编号 " + ids.joined(separator: "、")))
    }

    static func workItem(_ it: WorkItem) -> ChatQuote {
        var lines: [String] = []
        lines.append([it.typeName, it.status, "判断：" + it.verdict].filter { !$0.isEmpty }.joined(separator: " · ")
                     + (it.score.map { " · 信心分 \($0)" } ?? ""))
        if let s = it.summary, !s.isEmpty { lines.append(s) } else if !it.reason.isEmpty { lines.append(clip(it.reason, 200)) }
        if let n = it.needs, !n.isEmpty { lines.append("要补：" + n.joined(separator: "；")) }
        return ChatQuote(key: "issue:" + it.code, kind: "工作项", title: it.code + " " + it.title, body: lines.joined(separator: "\n"),
                         context: "工作项 notchctl issue show --code \(it.code)" + (it.url.isEmpty ? "" : "；链接 \(it.url)"))
    }

    static func note(_ n: Note) -> ChatQuote {
        let s = NoteMD.summary(n.text)
        return ChatQuote(key: "note:" + n.id, kind: "备忘", title: clip(s, 40), body: s.count > 40 ? clip(s, 400) : "",
                         context: "备忘编号 \(n.id)（notchctl note edit/delete --id 用）")
    }

    static func action(_ c: ActionCard, last: ActionRun?) -> ChatQuote {
        var lines: [String] = [c.isScript ? "脚本动作" : "交给 AI 的动作"]
        if !c.ask.isEmpty { lines.append("做什么：" + clip(c.ask, 200)) }
        if let r = last {
            let st = ["running": "在跑", "ok": "做完了", "failed": "没成功", "needsReply": "做完了，最后在问我"][r.status] ?? r.status
            lines.append("上次执行：" + st + (r.summary.isEmpty ? "" : " · " + clip(r.summary, 200)))
        }
        return ChatQuote(key: "action:" + c.id, kind: "动作", title: c.name, body: lines.joined(separator: "\n"),
                         context: "动作编号 \(c.id)（notchctl action run --id 用）" + (last.map { "；上次执行 --run \($0.id)" } ?? ""))
    }

    static func candidate(_ c: ActionCandidate) -> ChatQuote {
        ChatQuote(key: "cand:" + c.id, kind: "动作建议", title: c.title, body: clip(c.what, 300),
                  context: "AI 找出来的动作建议（还没建成动作），反复做过 \(c.count) 次")
    }

    static func run(_ r: RunItem) -> ChatQuote {
        ChatQuote(key: "run:" + r.id, kind: "进行中", title: r.title,
                  body: [r.tool, r.project, r.pending > 0 ? "等我允许 \(r.pending) 条" : ""].filter { !$0.isEmpty }.joined(separator: " · "),
                  context: "在跑的会话编号 \(r.sessionId)（notchctl run messages/send --id 用）")
    }

    static func selection(_ text: String, from kind: String) -> ChatQuote {
        ChatQuote(key: "sel:" + UUID().uuidString, kind: kind, title: "选中的文字", body: clip(text, 1500))
    }
}

// MARK: - 悬浮对话框的状态（单独一个，只让悬浮框自己盯着，不连带重画列表）

@MainActor
final class QuoteStore: ObservableObject {
    static let shared = QuoteStore()
    static let client = QuoteStore()
    @Published var expanded = false
    @Published private(set) var quotes: [ChatQuote] = []
    @Published var text = ""
    /// 每加一条引用加 1，让输入框重新拿到光标
    @Published private(set) var focusTick = 0
    /// 弹窗的状态（切页签、收详情、让弹窗接管键盘用），Pet 里设
    weak var model: NotchModel?

    var isOpen: Bool { !quotes.isEmpty }

    private var escMonitor: Any?

    func add(_ q: ChatQuote) {
        if !quotes.contains(where: { $0.key == q.key }) {
            withAnimation(.easeOut(duration: 0.15)) { quotes.append(q) }
        }
        focusTick += 1
        guard self === Self.shared else { return }
        model?.onWantKey()
        watchEsc()
    }
    func remove(_ id: String) {
        withAnimation(.easeOut(duration: 0.15)) { quotes.removeAll { $0.id == id } }
        if quotes.isEmpty && self === Self.shared { close() }
    }
    func close() {
        withAnimation(.easeOut(duration: 0.15)) { quotes = [] }
        text = ""
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
    }

    /// 悬浮框开着时，在弹窗里按 Esc（光标不在输入框里也算）就收起
    private func watchEsc() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated {
                let qs = QuoteStore.shared
                guard e.keyCode == 53, e.window is FloatPanel, qs.isOpen, qs.model?.tab != 6 else { return e }
                qs.close()
                return nil
            }
        }
    }

    var question: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 发送：切到助手页签，引用 + 问题作为一条主人消息交给总管
    func send() {
        let a = AssistantStore.shared
        let available = AssistBackend.available
        guard (self === Self.client || !quotes.isEmpty), !question.isEmpty, !a.busy, let first = available.first else { return }
        if !available.contains(a.backend) { a.backend = first }
        if self === Self.client { expanded = true }
        let qs = quotes, t = question
        if let m = model { m.preview = nil; m.detail = nil; m.tab = 6 }
        a.send(t, quotes: qs)
        close()
    }
}

/// 条目上加右键菜单「引用到对话」
extension View {
    func quoteMenu(_ make: @escaping () -> ChatQuote) -> some View {
        modifier(QuoteMenu(make: make))
    }
}

private struct ClientQuoteKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var clientQuotes: Bool {
        get { self[ClientQuoteKey.self] }
        set { self[ClientQuoteKey.self] = newValue }
    }
}

private struct QuoteMenu: ViewModifier {
    @Environment(\.clientQuotes) var client
    let make: () -> ChatQuote
    func body(content: Content) -> some View {
        content.contentShape(Rectangle()).contextMenu {
            Button { (client ? QuoteStore.client : QuoteStore.shared).add(make()) } label: {
                Label("引用到对话", systemImage: "quote.bubble")
            }
        }
    }
}

// MARK: - 悬浮对话框：盖在当前页签底部

struct QuoteComposerLayer: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var qs = QuoteStore.shared
    var body: some View {
        // 在助手页签上不显示（那里本来就有输入框）；引用留着，切回别的页签还在
        if qs.isOpen && model.tab != 6 {
            VStack { Spacer(minLength: 0); QuoteComposer(qs: qs) }
                .padding(.horizontal, 18).padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

struct QuoteComposer: View {
    @ObservedObject var qs: QuoteStore
    @ObservedObject var a = AssistantStore.shared
    private let purple = Color(red: 0.49, green: 0.36, blue: 0.96)

    var noAI: Bool { AssistBackend.available.isEmpty }
    var canSend: Bool { !qs.question.isEmpty && !a.busy && !noAI }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "quote.bubble").font(.system(size: FS.iconSmall)).foregroundStyle(purple)
                Text("引用到对话 · 发给\(bossName)").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Button { qs.close() } label: {
                    Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.55))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).help("关闭（Esc），引用一起清掉")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(qs.quotes) { q in card(q) }
                }
            }.frame(maxHeight: 170).fixedSize(horizontal: false, vertical: qs.quotes.count <= 2)
            HStack(alignment: .bottom, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    ReplyTextField(text: $qs.text, dark: true, onSubmit: { qs.send() }, onAttach: { _ in },
                                   onCancel: { qs.close() }, focusTick: qs.focusTick)
                        .frame(height: 52)
                        .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
                    if qs.text.isEmpty {
                        Text("问点什么，回车发送").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.45))
                            .padding(.top, 6).padding(.leading, 6).allowsHitTesting(false)
                    }
                }
                Button { qs.send() } label: {
                    Text("发送").font(.system(size: FS.button, weight: .semibold)).frame(width: 58, height: 34)
                        .foregroundStyle(.white).background(purple.opacity(canSend ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(!canSend)
            }
            if a.busy {
                Text("\(bossName)这一轮还没做完，做完才能发").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).lineLimit(1)
            } else if noAI {
                Text("本机还没有能用的 AI，到设置 → 外部工具里打开").font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.75, blue: 0.4))
            }
        }
        .padding(12)
        .background(Color(red: 0.13, green: 0.12, blue: 0.16), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(purple.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 16, y: 4)
    }

    func card(_ q: ChatQuote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(purple).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(q.title.isEmpty ? q.kind : q.kind + " · " + q.title).font(.system(size: FS.small, weight: .semibold))
                    .foregroundStyle(Color(white: 0.9)).lineLimit(1).truncationMode(.tail)
                if !q.body.isEmpty {
                    Text(q.body).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button { qs.remove(q.id) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: FS.iconSmall)).foregroundStyle(Color(white: 0.45))
            }.buttonStyle(.plain).help("去掉这条引用")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6).padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 助手页签里主人消息上方的引用块
struct AsstQuoteBlock: View {
    var text: String
    var body: some View {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.45)).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(lines.first ?? "")).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.85))
                    .fixedSize(horizontal: false, vertical: true)
                if lines.count > 1 {
                    Text(String(lines[1])).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.62)).lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .padding(.vertical, 6).padding(.horizontal, 8)
        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }
}
