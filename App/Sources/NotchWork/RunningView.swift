import SwiftUI

private let runGreen = Color(red: 0.45, green: 0.85, blue: 0.62)
private let msgFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()

/// 「已经跑了 N 分钟」
func runElapsed(_ since: Date, now: Date = Date()) -> String {
    let m = max(0, Int(now.timeIntervalSince(since) / 60))
    if m < 1 { return "不到 1 分钟" }
    if m < 60 { return "\(m) 分钟" }
    if m < 1440 { return m % 60 == 0 ? "\(m / 60) 小时" : "\(m / 60) 小时 \(m % 60) 分" }
    return "\(m / 1440) 天 \((m % 1440) / 60) 小时"
}

func runToolBadge(_ t: String) -> Badge {
    Badge(text: t, fg: Color(red: 0.56, green: 0.69, blue: 1), bg: Color(red: 0.11, green: 0.17, blue: 0.29), fs: FS.small)
}

// MARK: - 「进行中」页签：每行 工具 + 标题 + 项目 + 跑了多久，点一行看详情

struct RunningTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var run: RunningStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(run.items.isEmpty ? "" : "\(run.items.count) 个会话正在跑").font(.system(size: FS.small)).foregroundStyle(.secondary)
                Spacer()
                Button("刷新") { run.refresh() }.buttonStyle(.plain).font(.system(size: FS.button)).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !run.loaded { Text("正在读取…").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    else if run.items.isEmpty { Text("现在没有 AI 在跑").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(run.items) { it in RunRow(model: model, item: it) }
                }
            }
        }
    }
}

struct RunRow: View {
    @ObservedObject var model: NotchModel
    var item: RunItem

    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = "run:" + item.id } } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        runToolBadge(item.tool)
                        Text(item.title).font(.system(size: FS.body)).lineLimit(1)
                        if item.pending > 0 { Badge(text: "等你允许", fg: Color(red: 1, green: 0.75, blue: 0.4), bg: Color.orange.opacity(0.16), fs: FS.small) }
                    }
                    TimelineView(.periodic(from: .now, by: 20)) { ctx in
                        // 「已跑」放在「来自」前面：父会话名长，一行放不下时截掉的是名字，不是时间
                        Text([item.project, "已跑 " + runElapsed(item.since, now: ctx.date),
                              item.parentName.isEmpty ? "" : "来自：" + OrcaLookup.short(item.parentName, 14)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.45)).padding(.top, 5)
            }
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(runGreen).frame(width: 3).padding(.vertical, 4) }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
        .quoteMenu { [item] in .run(item) }
    }
}

// MARK: - 详情弹窗：顶部工具、标题、项目、跑了多久；下面是主人发过的消息，最新在上，长消息可展开

struct RunningDetailView: View {
    var itemId: String
    @ObservedObject var model: NotchModel
    @ObservedObject var run: RunningStore
    @State private var openMsgs: Set<String> = []
    @State private var parentOpening = false
    @State private var parentHint: String? = nil
    @State private var parentError: String? = nil

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    /// 进行中的灵基会话本来就有真实会话号，借「对话」的壳直接复用回复框
    func replyConv(_ it: RunItem) -> Conv {
        Conv(id: "run:" + it.id, tool: it.tool, session: it.sessionId, work: "", title: it.title, next: nil, who: "ai", size: "small", status: "open")
    }

    var body: some View {
        ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }.buttonStyle(.plain)
            if let it = run.items.first(where: { $0.id == itemId }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        runToolBadge(it.tool)
                        Button("查看完整对话") { model.set(false); Actions.goBack(replyConv(it)) }
                        if it.kind == .lingee, LingeeChannel(tool: it.tool) != nil { ReplyButton(c: replyConv(it), dark: true) }
                        Spacer()
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold)).frame(width: 30, height: 26)
                                .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain).help("关闭（Esc）")
                    }
                    Text(it.title).font(.system(size: FS.title, weight: .semibold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    VStack(alignment: .leading, spacing: 6) {
                        if !it.project.isEmpty { kv("项目", it.project) }
                        TimelineView(.periodic(from: .now, by: 20)) { ctx in kv("已经跑了", runElapsed(it.since, now: ctx.date)) }
                        if let w = run.workName(it) { kv("属于工作", w) }
                        if !it.parentName.isEmpty { parentRow(it) }
                    }
                    if it.kind == .lingee, LingeeChannel(tool: it.tool) != nil {
                        ReplyArea(c: replyConv(it), dark: true)
                    }
                    Text("我在这个会话里发过的消息（最新在上）").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.5)).padding(.top, 4)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let ms = run.messages[it.id] {
                                if ms.isEmpty { Text("没有找到你发的消息").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.55)) }
                                ForEach(ms) { m in msg(m) }
                            } else { Text("加载中…").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.55)) }
                        }.padding(.trailing, 4)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
                .padding(14).padding(.top, 4)
                .foregroundStyle(.white)
                .onAppear { run.loadMessages(it) }
            } else {
                // 跑完了：从列表里消失，弹窗里也说一声
                VStack(spacing: 8) {
                    Text("这个会话已经不在跑了").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6))
                    Button("关闭") { close() }.buttonStyle(.plain).font(.system(size: FS.button)).foregroundStyle(.secondary)
                }
            }
        }.transition(.opacity)
    }

    func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(k).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).frame(width: 76, alignment: .leading)
            Text(v).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    /// 来源对话：Orca 派活的那个父会话；能在 Orca 里找到就可以点过去
    func parentRow(_ it: RunItem) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("来源对话").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).frame(width: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                if it.parentChat.isEmpty {
                    Text(it.parentName).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } else {
                    Button { openParent(it) } label: {
                        Text(it.parentName).font(.system(size: FS.body)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1)).underline()
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(.plain).help("在 Orca 里打开这个对话").disabled(parentOpening)
                }
                if parentOpening { Text("正在打开…").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)) }
                if let h = parentHint { Text(h).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).fixedSize(horizontal: false, vertical: true) }
                if let e = parentError { Text(e).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.5, blue: 0.45)).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    func openParent(_ it: RunItem) {
        parentOpening = true; parentHint = nil; parentError = nil
        let chat = it.parentChat, name = it.parentName
        Task {
            do { let h = try await OrcaLookup.openChat(chat, name: name); parentHint = h.isEmpty ? nil : h }
            catch { parentError = "打开失败：" + ((error as? TodoError)?.message ?? error.localizedDescription) }
            parentOpening = false
        }
    }

    func msg(_ m: RunMsg) -> some View {
        let long = m.text.count > 220 || m.text.filter({ $0 == "\n" }).count > 4
        let open = openMsgs.contains(m.id)
        return VStack(alignment: .leading, spacing: 4) {
            Text(msgFmt.string(from: m.at)).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45))
            Text(m.text).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88))
                .lineLimit(long && !open ? 4 : nil).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if long {
                Button(open ? "收起" : "展开") { if open { openMsgs.remove(m.id) } else { openMsgs.insert(m.id) } }
                    .buttonStyle(.plain).font(.system(size: FS.button)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).padding(.horizontal, 12)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
    }
}
