import SwiftUI

struct ConversationPage: View {
    @ObservedObject var nav: ClientNav
    @ObservedObject private var zoom = ClientZoom.shared
    @State private var sessions: [HistorySession] = []
    @State private var source = "全部"
    @State private var query = ""
    @State private var loading = true
    @State private var revision = 0

    var body: some View {
        VStack(spacing: UI.gap) {
            if let id = nav.conversationID {
                let item = sessions.first { $0.id == id || (!id.isEmpty && $0.nativeID == id) }
                HStack {
                    Button { nav.conversationID = nil; revision += 1 } label: { Label("会话列表", systemImage: "chevron.left") }
                    Text(id.isEmpty ? "新建 Kiro 会话" : item?.title ?? id).font(UI.headline).lineLimit(1)
                    Spacer()
                    if !id.isEmpty {
                        Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }.help("刷新对话")
                    }
                }
                if id.isEmpty {
                    KiroNewChat(nav: nav)
                } else if let item {
                    ConversationThread(item: item, revision: revision).id(item.id)
                } else if loading { ProgressView() }
                else {
                    ClientEmptyState(icon: "bubble.left.and.bubble.right", title: "本机没有找到这条对话", hint: id)
                    Spacer()
                }
            } else {
                list
            }
        }
        .padding(.horizontal, UI.pad).padding(.bottom, UI.gap)
        .onChange(of: nav.conversationID) { previous, current in
            if previous == "", current != nil { revision += 1 }
        }
        .task(id: revision) {
            loading = true
            let result = await Task.detached(priority: .utility) { ConversationHistory.list() }.value
            guard !Task.isCancelled else { return }
            sessions = result
            loading = false
        }
    }

    var list: some View {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = ["全部"] + Set(sessions.map(\.label)).sorted()
        let filtered = source == "全部" ? sessions : sessions.filter { $0.label == source }
        let matches = key.isEmpty ? filtered : filtered.filter {
            $0.title.localizedCaseInsensitiveContains(key) || $0.cwd.localizedCaseInsensitiveContains(key) || $0.id.localizedCaseInsensitiveContains(key) || $0.nativeID.localizedCaseInsensitiveContains(key)
        }
        return VStack(spacing: UI.gap) {
            HStack {
                Picker("来源", selection: $source) {
                    ForEach(sources, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: cz(118))
                TextField("搜索标题、项目目录或会话编号", text: $query).textFieldStyle(ZFieldStyle())
                if loading { ProgressView().controlSize(.small) }
                else { Text("\(matches.count) 个会话").font(UI.meta).foregroundStyle(.secondary) }
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }.disabled(loading)
                Button { nav.conversationID = "" } label: { Label("新建 Kiro 对话", systemImage: "plus") }.buttonStyle(.borderedProminent)
            }
            if matches.isEmpty && !loading {
                ClientEmptyState(icon: "bubble.left.and.bubble.right", title: key.isEmpty ? "没有找到本地对话" : "没有匹配的会话")
            }
            ScrollView {
                LazyVStack(spacing: UI.row) {
                    ForEach(matches) { row in
                        Button { nav.conversationID = row.id } label: {
                            HStack {
                                Text(row.label).font(UI.meta.weight(.medium)).foregroundStyle(UI.accent)
                                    .frame(width: cz(84)).padding(.vertical, cz(5))
                                    .background(UI.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: UI.chipRadius))
                                VStack(alignment: .leading, spacing: cz(5)) {
                                    Text(verbatim: row.title).font(UI.headline).lineLimit(1)
                                    Text(row.cwd.isEmpty ? row.id : row.cwd).font(UI.meta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(row.updated.formatted(date: .abbreviated, time: .shortened)).font(UI.meta).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.uiCard().contentShape(Rectangle())
                        }.buttonStyle(.plain).help(row.id)
                    }
                }.padding(cz(2))
            }
        }
    }
}

private struct ConversationThread: View {
    let item: HistorySession
    var id: String { item.sid }
    let revision: Int
    @ObservedObject private var replies = ReplyStore.shared
    @State private var messages: [ChatMsg] = []
    @State private var loaded = false
    @State private var input = ""
    @Environment(\.colorScheme) private var scheme

    var conversation: Conv {
        Store.shared.data.conversations.first { $0.session == id && $0.tool == item.source }
            ?? Conv(id: item.source + "::" + id, tool: item.source, session: id, work: "", title: item.title, next: nil, who: "me", size: "small", status: "open")
    }

    var body: some View {
        let c = conversation
        let state = replies.state(c.id)
        let busy = replies.isBusy(c.id)
        let info = replies.info[c.id]
        VStack(alignment: .leading, spacing: UI.row) {
            Text([item.label, item.cwd, id].filter { !$0.isEmpty }.joined(separator: "   ·   ")).font(UI.meta).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: UI.gap) {
                        if !loaded { ProgressView() }
                        else if messages.isEmpty { ClientEmptyState(icon: "text.bubble", title: "暂无可读消息", hint: "请检查本地记录是否存在，或稍后刷新。") }
                        ForEach(messages) { message in
                            let mine = message.role == "user"
                            VStack(alignment: .leading, spacing: cz(5)) {
                                HStack {
                                    Text(mine ? "我" : item.label).font(UI.headline).foregroundStyle(UI.accent)
                                    if let date = message.at { Text(date.formatted(date: .abbreviated, time: .shortened)).font(UI.caption).foregroundStyle(.secondary) }
                                }
                                if mine { Text(verbatim: message.text).textSelection(.enabled) }
                                else { MarkdownView(text: message.text, size: cz(13), color: .primary, dark: scheme == .dark) }
                            }
                            .padding(cz(12))
                            .background(mine ? UI.accent.opacity(0.10) : UI.cardBg, in: RoundedRectangle(cornerRadius: UI.radius))
                            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
                        }
                        if busy, let state { Text("正在发送 · " + state.sent).foregroundStyle(.secondary).lineLimit(2) }
                        if let state, state.phase == .done, loaded, messages.last?.role != "assistant" {
                            Text(state.answer).textSelection(.enabled).uiCard()
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                }
                .onChange(of: messages.last?.id) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            Divider()
            if state?.phase == .sentOrca { Text("已发送到 Orca 原聊天").foregroundStyle(.secondary) }
            if let state, state.phase == .failed { Text(state.error).foregroundStyle(.red).textSelection(.enabled) }
            if busy {
                HStack { ProgressView().controlSize(.small); Text("正在回复…"); Button("取消") { replies.cancel(c.id) } }
            } else if ["Codex", "Claude Code", "灵基 CLI"].contains(item.source) {
                Text("仅查看本地对话记录").font(UI.meta).foregroundStyle(.secondary)
            } else if let info {
                if case .none(let reason) = info.route { Text(reason).foregroundStyle(.secondary) }
                else if info.running { Text("会话正在运行，结束后可继续回复").foregroundStyle(.secondary) }
                else if !messages.isEmpty {
                    HStack {
                        TextField("继续对话…", text: $input, axis: .vertical).lineLimit(1...5).textFieldStyle(ZFieldStyle())
                        Button("发送") {
                            replies.send(c, route: info.route, text: input)
                            input = ""
                        }.keyboardShortcut(.return, modifiers: .command).disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if case .orca = info.route { Text("发送到 Orca 原聊天").font(UI.meta) }
                    else if case .lingee = info.route { Text("发送到灵基原会话").font(UI.meta) }
                    else { Text(replies.allowWrite ? "Kiro CLI · 可改文件和运行命令" : "Kiro CLI · 只读").font(UI.meta).foregroundStyle(.secondary) }
                }
            }
        }
        .task(id: "\(revision)-\(busy)-\(state?.phase.rawValue ?? "")") {
            repeat {
                await replies.refresh(c)
                let rows = await Task.detached { ConversationHistory.messages(item) }.value
                guard !Task.isCancelled else { return }
                messages = rows
                loaded = true
                guard busy || replies.info[c.id]?.running == true else { break }
                try? await Task.sleep(for: .seconds(4))
            } while !Task.isCancelled
        }
    }
}

private struct KiroNewChat: View {
    @ObservedObject var nav: ClientNav
    @ObservedObject private var replies = ReplyStore.shared
    @State private var cwd = NSHomeDirectory()
    @State private var input = ""
    private let c = Conv(id: "kiro-new", tool: "Kiro", session: "", work: "", title: "新建 Kiro 会话", next: nil, who: "me", size: "small", status: "open")

    var body: some View {
        let busy = replies.isBusy(c.id)
        VStack(alignment: .leading, spacing: UI.gap) {
            HStack {
                Text(cwd).lineLimit(1).truncationMode(.middle)
                Button("选择项目目录") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let path = panel.url?.path { cwd = path }
                }.disabled(busy)
            }
            TextField("想让 Kiro 做什么？", text: $input, axis: .vertical).lineLimit(3...10).textFieldStyle(ZFieldStyle()).disabled(busy)
            HStack {
                Text(replies.allowWrite ? "Kiro CLI · 可改文件和运行命令" : "Kiro CLI · 只读").foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small); Button("取消") { replies.cancel(c.id) } }
                else {
                    Button("发送") {
                        replies.startKiro(c, cwd: cwd, text: input) { sid in
                            replies.dismiss(c.id)
                            if nav.conversationID == "" { nav.conversationID = sid }
                        }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let st = replies.state(c.id) {
                if st.phase == .failed { Text(st.error).foregroundStyle(.red) }
                if st.phase == .done { ScrollView { Text(st.answer).textSelection(.enabled) } }
            }
            Spacer()
        }
    }
}
