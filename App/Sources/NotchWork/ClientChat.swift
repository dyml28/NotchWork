import SwiftUI

/// 输入栏占用固定的底部空间。历史浮在上方，展开时不重新布局业务页。
struct ClientChat: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject private var draft = QuoteStore.client
    @ObservedObject private var assistant = AssistantStore.shared
    @ObservedObject private var tools = ToolsStore.shared
    let historyHeight: CGFloat
    private var panelHeight: CGFloat {
        assistant.messages.isEmpty ? min(cz(104), historyHeight) : historyHeight
    }

    private var inputHeight: CGFloat {
        let breaks = draft.text.lazy.filter { $0.isNewline }.prefix(2).count
        return cz(26 + CGFloat(breaks) * 18)
    }

    var body: some View {
        let unavailable = AssistBackend.available.isEmpty
        let ready = !draft.question.isEmpty && !assistant.busy && !unavailable
        VStack(alignment: .leading, spacing: cz(6)) {
            if draft.isOpen { references }
            HStack(spacing: cz(7)) {
                Button { draft.expanded.toggle() } label: {
                    HStack(spacing: cz(5)) {
                        Image(systemName: "bubble.left.and.text.bubble.right.fill")
                        Text("助手").lineLimit(1)
                        Image(systemName: draft.expanded ? "chevron.down" : "chevron.up").font(UI.caption)
                    }.font(UI.callout.weight(.medium)).foregroundStyle(UI.accent)
                        .padding(.horizontal, cz(10)).frame(height: cz(24))
                        .background(UI.accent.opacity(0.11), in: Capsule())
                }.help(draft.expanded ? "收起对话" : "与" + bossName + "对话")
                Divider().frame(height: cz(20))
                ReplyTextField(text: $draft.text, dark: false, onSubmit: { draft.send() }, onAttach: { _ in },
                               onCancel: { draft.expanded = false }, focusTick: draft.focusTick, autofocus: false, editorID: "client.chat", verticalInset: cz(5))
                    .frame(height: inputHeight)
                    .overlay(alignment: .leading) {
                        if draft.text.isEmpty {
                            Text(draft.isOpen ? "针对引用的内容提问…" : "问点什么，或右键引用页面内容…")
                                .foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6).allowsHitTesting(false)
                        }
                    }
                    .help("回车发送，Shift + 回车换行")
                if assistant.busy {
                    ProgressView().controlSize(UI.smallControl)
                    Button("停止") { assistant.stop() }.foregroundStyle(.orange).help(assistant.statusText)
                } else {
                    if unavailable { Text("请启用 AI").help("设置 → 外部工具").font(UI.meta).foregroundStyle(.secondary) }
                    Button { draft.send() } label: {
                        Image(systemName: "arrow.up").font(UI.section).foregroundStyle(ready ? Color(nsColor: .windowBackgroundColor) : .white)
                            .frame(width: cz(24), height: cz(24))
                            .background(ready ? UI.accent : Color.secondary.opacity(0.45), in: Circle())
                    }.disabled(!ready).help("发送")
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, cz(8)).padding(.vertical, cz(4))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cz(13)))
        .overlay(RoundedRectangle(cornerRadius: cz(13)).stroke(UI.accent.opacity(draft.isOpen ? 0.55 : 0.22)))
        .shadow(color: .black.opacity(0.1), radius: 10, y: 3)
        .background(ChatBoundary(history: false))
        .overlay(alignment: .top) {
            if draft.expanded {
                ClientHistory()
                    .frame(height: panelHeight)
                    .background(ChatBoundary(history: true))
                    .offset(y: -panelHeight - cz(8))
                    .transition(.opacity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            draft.expanded = false
        }
        .onDisappear { draft.expanded = false }
        .animation(UI.quick, value: draft.expanded)
        .frame(maxWidth: cz(560))
        .padding(.horizontal, UI.pad).padding(.vertical, cz(7))
        .frame(maxWidth: .infinity)
    }

    private var references: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: cz(6)) {
                    ForEach(draft.quotes) { q in
                        HStack(spacing: cz(6)) {
                            Image(systemName: "quote.opening")
                            Text(q.kind + " · " + q.title).lineLimit(1).truncationMode(.tail)
                            Button { draft.remove(q.id) } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.help("移除引用")
                        }.font(UI.meta).foregroundStyle(UI.accent)
                            .padding(cz(7)).frame(maxWidth: cz(260))
                            .background(UI.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: UI.chipRadius))
                            .help(q.display).id(q.id)
                    }
                }
            }.onChange(of: draft.quotes.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .trailing) }
            }
        }
    }
}

private struct ClientHistory: View {
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var picking = false
    var body: some View {
        VStack(spacing: cz(10)) {
            HStack {
                Text(bossName).font(UI.section).lineLimit(1)
                RuntimePill(open: $picking).disabled(assistant.busy)
                    .popover(isPresented: $picking) {
                        RuntimeMenu(shown: AssistBackend.available) { picking = false }
                            .environment(\.colorScheme, .dark)
                    }
                Text(assistant.statusText).font(UI.meta).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button { QuoteStore.client.expanded = false } label: {
                    Image(systemName: "chevron.down").padding(cz(5))
                }.help("收起对话")
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: cz(12)) {
                        if assistant.messages.isEmpty {
                            Text("右键引用多个条目后，可以一起提问。").foregroundStyle(.secondary)
                        }
                        ForEach(AssistantStore.grouped(assistant.messages.filter { $0.parent == nil })) { m in
                            AsstRow(m: m).quoteMenu {
                                ChatQuote(key: "assistant:" + m.id, kind: "对话", title: m.role == .user ? "我" : bossName,
                                          body: ChatQuote.clip(m.text, 1500))
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.trailing, cz(5))
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: assistant.messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: assistant.messages.last?.text.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .padding(UI.gap)
        .background(Color(red: 0.085, green: 0.105, blue: 0.14), in: RoundedRectangle(cornerRadius: UI.radius))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
        .onChange(of: assistant.busy) { _, busy in if busy { picking = false } }
    }
}

/// 用两个独立的实际边界，跟随引用增减、窗口大小和字体比例变化。
private struct ChatBoundary: NSViewRepresentable {
    let history: Bool

    final class Marker: NSView {
        var history = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let client = window as? ClientNSWindow else { return }
            if history { client.chatHistory = self } else { client.chatBar = self }
        }
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.history = history
        return marker
    }

    func updateNSView(_ view: Marker, context: Context) {}
}
