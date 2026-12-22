import SwiftUI

// MARK: - 客户端窗口里的「动作追问」页
// 显示一次动作执行的全部来回：最开始的提示词、Kiro 每一轮的回答、我后来的每次追问；底部输入框接着聊；中间过程折叠在回答下面。
// 内容读自 Kiro 自己的记录（~/.kiro/sessions/cli/<对话编号>.jsonl）；读不到就用应用自己存的内容。

struct ActionChatPage: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var nav: ClientNav
    @ObservedObject var store = ActionStore.shared

    var body: some View {
        if let id = nav.actionRun, let r = store.run(byId: id), !r.isDone {
            ActionChatView(runId: r.id, store: store, back: store.openChats.count > 1 ? { nav.actionRun = nil } : nil)
                .id(r.id)
        } else {
            list
        }
    }

    var list: some View {
        VStack(alignment: .leading, spacing: cz(10)) {
            if store.openChats.isEmpty {
                ClientEmptyState(icon: "bubble.left.and.bubble.right", title: "暂无追问", hint: "动作执行后，点击「继续追问」就能在这里接着聊。")
            } else {
                Text("还没点「完成」的执行").font(UI.callout).foregroundStyle(.secondary)
                ForEach(store.openChats) { r in
                    Button { nav.actionRun = r.id } label: {
                        HStack(spacing: cz(8)) {
                            actionIcon(r.icon, size: cz(15))
                            Text(r.cardName).font(.system(size: cz(13)))
                            actionStatusBadge(r, fs: cz(11))
                            Spacer()
                            Text(r.summary).font(UI.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .uiCard().contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .quoteMenu { ChatQuote(key: "execution:" + r.id, kind: "动作追问", title: r.cardName, body: ChatQuote.clip(r.summary, 800), context: "执行编号 " + r.id) }
                }
            }
            Spacer()
        }.padding(UI.pad)
    }
}

struct ActionChatView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var runId: String
    @ObservedObject var store: ActionStore
    var back: (() -> Void)? = nil
    @State private var msgs: [ChatMsg] = []
    @State private var fromKiro = true
    @State private var input = ""
    @State private var openSteps: Set<String> = []

    var run: ActionRun? { store.run(byId: runId) }
    var busy: Bool { store.chatBusy.contains(runId) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: cz(12)) {
                        if !fromKiro {
                            Text(run?.runtime == .kiro ? "Kiro 自己的对话记录读不到，下面是应用自己保存的内容，没有中间过程。"
                                 : "下面是应用自己保存的对话（\(run?.runtime.label ?? "AI") 的中间过程不在这里显示）；追问时会把前面几轮一起带上。")
                                .font(UI.callout).foregroundStyle(.orange)
                        }
                        ForEach(msgs) { m in bubble(m) }
                        if let p = store.chatPending[runId] { bubble(ChatMsg(id: "pending", role: "user", text: p)) }
                        if busy {
                            HStack(spacing: cz(8)) { ProgressView().controlSize(UI.smallControl); Text("\(run?.runtime.label ?? "AI") 正在回答…").foregroundStyle(.secondary) }.padding(.leading, cz(4))
                        }
                        if let e = store.chatError[runId] { Text("没回答成：" + e).foregroundStyle(.red).textSelection(.enabled) }
                        Color.clear.frame(height: cz(1)).id("bottom")
                    }.padding(cz(16))
                }
                .onChange(of: msgs.count) { _ in proxy.scrollTo("bottom") }
                .onChange(of: busy) { _ in proxy.scrollTo("bottom") }
                .onAppear { proxy.scrollTo("bottom") }
            }
            Divider()
            inputBar
        }
        .onAppear { reload() }
        .onChange(of: busy) { b in if !b { reload() } }
    }

    var header: some View {
        HStack(spacing: cz(8)) {
            if let back { Button { back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.borderless).help("回到列表") }
            if let r = run {
                actionIcon(r.icon, size: cz(16))
                Text(r.cardName).font(UI.headline)
                actionStatusBadge(r, fs: cz(11))
                Text(r.cwd).font(UI.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let c = store.cards.first(where: { $0.id == run?.cardId }) {
                Text("可用工具：" + (c.tools.isEmpty ? "无" : c.tools.joined(separator: "、"))).font(UI.caption).foregroundStyle(.secondary)
            }
            Button("完成") { store.markDone(runId); back?() }.disabled(busy)
                .help("标记完成，面板上不再显示（历史记录保留）")
        }.padding(.horizontal, cz(16)).padding(.vertical, cz(10))
    }

    var inputBar: some View {
        VStack(alignment: .leading, spacing: cz(6)) {
            if let c = store.cards.first(where: { $0.id == run?.cardId }), c.writes {
                Text("这个动作会对外写东西（\(c.writesNote.isEmpty ? "推送、提缺陷、发消息等" : c.writesNote)）。追问时 AI 仍可能再次执行，说清楚你要它做什么。")
                    .font(UI.caption).foregroundStyle(.orange)
            }
            HStack(alignment: .bottom, spacing: cz(8)) {
                TextField("继续追问…（回车发送，⌥回车换行）", text: $input, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...6)
                    .padding(cz(8)).background(Color.gray.opacity(0.14), in: RoundedRectangle(cornerRadius: cz(8)))
                    .onSubmit { send() }
                    .disabled(busy)
                Button(busy ? "回答中…" : "发送") { send() }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(cz(12))
    }

    func send() {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        input = ""
        store.followUp(runId, t)
    }

    func reload() {
        guard let r = run else { return }
        if let sid = r.sessionId, let m = ActionTranscript.load(sid) { msgs = m; fromKiro = true }
        else { msgs = ActionTranscript.fallback(r); fromKiro = false }
    }

    @ViewBuilder
    func bubble(_ m: ChatMsg) -> some View {
        let mine = m.role == "user"
        HStack(alignment: .top, spacing: 0) {
            if mine { Spacer(minLength: cz(60)) }
            VStack(alignment: .leading, spacing: cz(6)) {
                Text(mine ? "我" : (run?.runtime.label ?? "AI")).font(UI.caption).foregroundStyle(.secondary)
                if !m.text.isEmpty {
                    Text(md(m.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if !m.steps.isEmpty {
                    DisclosureGroup(isExpanded: Binding(get: { openSteps.contains(m.id) }, set: { if $0 { openSteps.insert(m.id) } else { openSteps.remove(m.id) } })) {
                        VStack(alignment: .leading, spacing: cz(8)) {
                            ForEach(m.steps) { s in
                                VStack(alignment: .leading, spacing: cz(2)) {
                                    Text("\(s.failed ? "✗" : "✓") \(s.name)：\(s.detail)").font(.system(size: cz(10), design: .monospaced)).textSelection(.enabled)
                                        .foregroundStyle(s.failed ? Color.red : Color.primary)
                                    if !s.result.isEmpty {
                                        Text(s.result).font(.system(size: cz(10), design: .monospaced)).foregroundStyle(.secondary).lineLimit(8).textSelection(.enabled)
                                    }
                                }
                            }
                        }.padding(.top, cz(4))
                    } label: { Text("中间过程（用了 \(m.steps.count) 个工具）").font(UI.caption).foregroundStyle(.secondary) }
                }
            }
            .padding(cz(10))
            .background(mine ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.13), in: RoundedRectangle(cornerRadius: cz(10)))
            .quoteMenu { ChatQuote(key: "message:\(runId):\(m.id)", kind: "动作追问", title: run?.cardName ?? "追问", body: ChatQuote.clip(m.text, 1500), context: "执行编号 " + runId) }
            if !mine { Spacer(minLength: cz(60)) }
        }
    }

    func md(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
