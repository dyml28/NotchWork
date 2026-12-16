import AppKit
import SwiftUI

private let accent = Color(red: 0.49, green: 0.36, blue: 0.96)
private let warnRed = Color(red: 1, green: 0.54, blue: 0.54)
private let okGreen = Color(red: 0.45, green: 0.85, blue: 0.62)

// 字号常量 FS 在 Common.swift（弹窗所有页签共用）

/// 数字角标（页签名旁、小龙上共用同一个数）
struct CountBadge: View {
    var n: Int
    var body: some View {
        Text(n > 99 ? "99+" : "\(n)")
            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
            .background(Pal.red, in: Capsule())
    }
}

/// AI 待办里用的标签：比通用的大一号
struct TodoBadge: View {
    var text: String
    var fg: Color
    var bg: Color
    var body: some View {
        Text(text).font(.system(size: FS.small)).padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
    }
}

private let srcFg = Color(red: 0.56, green: 0.69, blue: 1)
private let srcBg = Color(red: 0.11, green: 0.17, blue: 0.29)

// MARK: - 「AI 待办」页签：默认只显示 来源·bot + 事项标题 + 问题一句话，点开看详情

struct AITodoTab: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var todo: AITodoStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !todo.loaded {
                        hint("正在读取…")
                    } else if todo.items.isEmpty && !todo.hasError {
                        hint("没有需要你处理的事项")
                    }
                    ForEach(todo.sortedItems) { it in TodoRow(model: model, todo: todo, item: it) }
                }
            }
        }
    }

    @ViewBuilder var header: some View {
        if let (src, msg) = todo.errors.sorted(by: { $0.key < $1.key }).first {
            // 出错不弹框，只在页签里写一行原因
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: FS.button))
                Text(msg == "Orca 未运行" || msg == OrcaApp.missing ? msg : "\(src) 读取失败：\(msg)").lineLimit(2)
                Spacer(minLength: 4)
                if msg == OrcaApp.missing, !OrcaApp.detected { Link("去官网下载", destination: URL(string: OrcaApp.site)!).foregroundStyle(.secondary) }
                Button("重试") { todo.refresh() }.buttonStyle(.plain).foregroundStyle(.secondary)
            }.font(.system(size: FS.button)).foregroundStyle(warnRed)
        } else {
            HStack(spacing: 4) {
                // 口径和 Orca 的「N 个需要你」一致：按事项条数，回复过但对方还没处理的也算
                let n = todo.badge, r = todo.repliedCount
                Text(n > 0 ? "需要你 \(n) 个事项" + (r > 0 ? "（其中 \(r) 个你已回复，对方还没处理）" : "") : "没有需要你处理的事项")
                if let w = todo.warnings.values.first { Text("· " + w).foregroundStyle(warnRed).lineLimit(1) }
                Spacer()
                Button(todo.refreshing ? "刷新中…" : "刷新") { todo.refresh() }.buttonStyle(.plain)
            }.font(.system(size: FS.button)).foregroundStyle(.secondary)
        }
    }

    func hint(_ t: String) -> some View { Text(t).font(.system(size: FS.body)).foregroundStyle(.secondary) }
}

struct TodoRow: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var todo: AITodoStore
    var item: TodoItem

    var open: Bool { model.expanded.contains(item.id) }
    var pending: Int { todo.unreplied(item) }
    /// 你已回复、对方还没处理（不在「再回复」中）
    var waitingThem: Bool { todo.repliedAll(item) && !todo.isAgain(item) }

    /// 收起时显示的「问题一句话」：第一个还没回复的问题；都回过了就显示你回的话
    var oneLine: String {
        if waitingThem {
            let ans = item.decisions.indices.compactMap { todo.replied[AITodoStore.key(item, $0)] }.joined(separator: "；")
            return "你已回复：" + ans
        }
        let i = item.decisions.indices.first { !todo.isReplied(item, $0) } ?? 0
        let q = item.decisions.indices.contains(i) ? item.decisions[i].question : ""
        return item.decisions.count > 1 && pending > 1 ? q + "（共 \(pending) 个问题）" : q
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { model.toggleExpand(item.id) } } label: {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            TodoBadge(text: item.sourceLabel, fg: srcFg, bg: srcBg)
                            if waitingThem { TodoBadge(text: "你已回复，对方还没处理", fg: okGreen, bg: okGreen.opacity(0.15)) }
                        }
                        Text(item.title).font(.system(size: FS.title, weight: .medium)).multilineTextAlignment(.leading)
                            .lineLimit(open ? nil : 2).fixedSize(horizontal: false, vertical: true)
                        if !open {
                            Text(oneLine).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.82)).lineLimit(2)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                        // 一眼认出是哪件事：事项所在的对话 + 多久前问的
                        let ctx = [item.chatTitle, todoAgo(item.askedAt)].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !ctx.isEmpty { Text(ctx).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    Button { withAnimation(.easeOut(duration: 0.15)) { model.detail = "todo:" + item.id } } label: {
                        Text("详情").font(.system(size: FS.small + 1)).padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(Color(white: 0.8)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).help("看 AI 遇到了什么")
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.45)).padding(.top, 6)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open { detail }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .leading) {
            // 还要你作答：橙色竖条；你已回复、对方还没处理：绿色竖条。两种都算在「需要你」里
            RoundedRectangle(cornerRadius: 2).fill(waitingThem ? okGreen.opacity(0.7) : Pal.orange).frame(width: 3).padding(.vertical, 4)
        }
    }

    var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !item.gist.isEmpty {
                Text(item.gist).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.68)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            ForEach(Array(item.decisions.enumerated()), id: \.offset) { i, d in
                DecisionView(todo: todo, item: item, idx: i, decision: d)
            }
            TodoSendBar(todo: todo, item: item)
        }.padding(.top, 2)
    }
}

struct DecisionView: View {
    @ObservedObject var todo: AITodoStore
    var item: TodoItem
    var idx: Int
    var decision: TodoDecision
    @State private var text = ""

    var key: String { AITodoStore.key(item, idx) }
    /// 本地记的「你上次回复的话」
    var last: String? { todo.replied[key] }
    /// 显示成「你已回复」（不能作答）；点了「再回复」就重新出选项
    var sent: String? { todo.canAnswer(item, idx) ? nil : last }
    var busy: Bool { todo.isSending(item) }
    var blank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var picked: [String] { todo.selection(item, idx) }
    /// 自己写的答案：所选里不属于任何选项的那些
    var others: [String] { picked.filter { p in !decision.replies.contains { $0.label == p } } }
    var multiWaiting: Bool { decision.multi && !picked.isEmpty && !todo.isAnswered(item, idx) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(decision.question).font(.system(size: FS.body + 1, weight: .semibold)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if decision.multi && sent == nil { TodoBadge(text: "可多选", fg: srcFg, bg: srcBg) }
            }
            if let s = sent {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(okGreen).font(.system(size: FS.body))
                    Text("你已回复：" + s + "，对方还没处理").font(.system(size: FS.body)).foregroundStyle(okGreen).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                if let l = last {
                    Text("上次回复：" + l).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(decision.replies.enumerated()), id: \.offset) { _, r in option(r) }
                if !others.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "pencil.circle.fill").foregroundStyle(accent).font(.system(size: FS.body))
                        Text("其他：" + others.joined(separator: "、")).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    TextField(decision.multi ? "或者自己写…（回车算选完这题）" : "或者自己写…（回车选中）", text: $text)
                        .textFieldStyle(.plain).font(.system(size: FS.body))
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
                        .onSubmit(sendText)
                    Button(action: sendText) {
                        Text(busy ? "发送中" : "确定").font(.system(size: FS.body, weight: .medium)).padding(.horizontal, 13).padding(.vertical, 7)
                            .foregroundStyle(blank || busy ? Color(white: 0.4) : .white)
                            .background(blank || busy ? Color(white: 0.14) : accent, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).disabled(blank || busy)
                }
                if multiWaiting {
                    Button { todo.confirmMulti(item, idx) } label: {
                        Text("选好了（\(picked.count) 项）").font(.system(size: FS.body, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 7)
                            .foregroundStyle(.white).background(busy ? Color(white: 0.14) : accent, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).disabled(busy)
                }
            }
        }
    }

    func sendText() { guard !blank, !busy else { return }; todo.chooseOther(item, idx, text: text); text = "" }

    func option(_ r: TodoReply) -> some View {
        let on = picked.contains(r.label)
        return Button { todo.choose(item, idx, label: r.label) } label: {
            HStack(alignment: .top, spacing: 8) {
                if decision.multi || on {
                    Image(systemName: on ? (decision.multi ? "checkmark.square.fill" : "checkmark.circle.fill") : "square")
                        .font(.system(size: FS.body)).foregroundStyle(on ? accent : Color(white: 0.4)).padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(r.label).font(.system(size: FS.body, weight: .medium)).multilineTextAlignment(.leading)
                        if r.recommended { TodoBadge(text: "推荐", fg: Color(red: 1, green: 0.85, blue: 0.4), bg: Color(red: 0.3, green: 0.24, blue: 0.08)) }
                        Spacer(minLength: 0)
                    }
                    if let d = r.detail, !d.isEmpty {
                        Text(d).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(Color(white: 0.92))
            .background(on ? accent.opacity(0.22) : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(on ? accent : (r.recommended ? accent.opacity(0.7) : .clear), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(busy)
    }
}

/// 事项下方的一行：多个问题时显示「已选 x/y」，发送中或失败时显示状态和重试
struct TodoSendBar: View {
    @ObservedObject var todo: AITodoStore
    var item: TodoItem

    var body: some View {
        let p = todo.progress(item)
        let err = todo.sendErrors[AITodoStore.sendKey(item)]
        if todo.repliedAll(item) && !todo.isAgain(item) {
            // 回过了但对方还没处理：仍可再回复一次（发出后覆盖本地记录）
            HStack(spacing: 8) {
                Text("对方还没处理你的回复，可以再回复一次").font(.system(size: FS.small + 1)).foregroundStyle(Color(white: 0.6))
                Spacer(minLength: 0)
                Button { todo.startAgain(item) } label: {
                    Text("再回复").font(.system(size: FS.small + 1, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 4)
                        .foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
            }
        } else if p.total > 1 || err != nil || todo.isSending(item) || todo.isAgain(item) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if p.total > 1 {
                        Text(todo.isSending(item) ? "正在发送…" : "已选 \(p.done)/\(p.total)，选完自动一起发送")
                            .font(.system(size: FS.small + 1, weight: .medium)).foregroundStyle(p.done == p.total ? okGreen : Color(white: 0.7))
                    }
                    Spacer(minLength: 0)
                    if todo.isAgain(item) && !todo.isSending(item) {
                        Button { todo.cancelAgain(item) } label: {
                            Text("取消再回复").font(.system(size: FS.small + 1)).padding(.horizontal, 10).padding(.vertical, 4)
                                .foregroundStyle(Color(white: 0.8)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                    if err != nil && !todo.isSending(item) {
                        Button { todo.trySend(item) } label: {
                            Text("重试").font(.system(size: FS.small + 1, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 4)
                                .foregroundStyle(.white).background(accent, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                }
                if let e = err { Text(e).font(.system(size: FS.small)).foregroundStyle(warnRed).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}

func todoAgo(_ d: Date?) -> String {
    guard let d else { return "" }
    let m = max(0, Date().timeIntervalSince(d) / 60)
    if m < 1 { return "刚刚问的" }
    if m < 60 { return "\(Int(m)) 分钟前问的" }
    if m < 1440 { return "\(Int(m / 60)) 小时前问的" }
    return "\(Int(m / 1440)) 天前问的"
}

// MARK: - 详情弹窗：以「AI 遇到了什么」为主。盖在面板上，Esc 或点外面关闭。数据在打开时才拉

struct TodoDetailView: View {
    var itemId: String
    @ObservedObject var model: NotchModel
    @ObservedObject var todo: AITodoStore
    @State private var infoOpen = false

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    var body: some View {
        ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }.buttonStyle(.plain)
            if let it = todo.item(itemId) {
                VStack(alignment: .leading, spacing: 8) {
                    topLine(it)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            encountered(it)
                            decide(it)
                            info(it)
                        }.padding(.trailing, 6)
                    }
                    footer(it)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
                .padding(14).padding(.top, 4)
                .foregroundStyle(.white)
                .onAppear { todo.loadDetail(it) }
            } else {
                Text("这个问题已经没有了").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6))
            }
        }.transition(.opacity)
    }

    func head(_ t: String) -> some View {
        Text(t).font(.system(size: FS.small + 1, weight: .semibold)).foregroundStyle(Color(white: 0.55))
    }
    func text(_ t: String, _ c: Color = Color(white: 0.88)) -> some View {
        Text(t).font(.system(size: FS.body)).foregroundStyle(c).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    /// 顶部一行：来源、所在对话标题、多久前问的
    func topLine(_ it: TodoItem) -> some View {
        HStack(spacing: 8) {
            TodoBadge(text: it.sourceLabel, fg: srcFg, bg: srcBg)
            Text([it.chatTitle, todoAgo(it.askedAt)].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).lineLimit(1)
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold)).frame(width: 32, height: 28)
                    .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).help("关闭（Esc）")
        }
    }

    @ViewBuilder func encountered(_ it: TodoItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            head("AI 遇到了什么")
            if let c = todo.details[it.id]?.conclusion {
                MarkdownView(text: c, size: FS.body)
            } else if todo.detailLoading.contains(it.id) || todo.details[it.id] == nil {
                text("加载中…", Color(white: 0.55))
            } else {
                if let e = todo.details[it.id]?.conclusionError { text("读取失败：" + e + "。先显示问题背景：", warnRed) }
                if !it.gist.isEmpty { MarkdownView(text: it.gist, size: FS.body) }
                else if todo.details[it.id]?.conclusionError == nil { text("没有可显示的背景", Color(white: 0.55)) }
            }
        }
    }

    @ViewBuilder func decide(_ it: TodoItem) -> some View {
        let c = todo.details[it.id]?.conclusion
        let showGist = !it.gist.isEmpty && c != nil && !(c!.contains(it.gist.trimmingCharacters(in: .whitespacesAndNewlines)))
        VStack(alignment: .leading, spacing: 10) {
            head("要你决定")
            if showGist { text(it.gist, Color(white: 0.72)) }
            ForEach(Array(it.decisions.enumerated()), id: \.offset) { i, d in
                DecisionView(todo: todo, item: it, idx: i, decision: d)
            }
            TodoSendBar(todo: todo, item: it)
        }
    }

    /// 事项标题、说明、做完标准、关联项：默认折叠
    @ViewBuilder func info(_ it: TodoItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.easeOut(duration: 0.15)) { infoOpen.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: infoOpen ? "chevron.down" : "chevron.right").font(.system(size: FS.iconSmall, weight: .semibold))
                    Text("事项信息").font(.system(size: FS.small + 1, weight: .semibold))
                    Spacer()
                }.foregroundStyle(Color(white: 0.55)).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if infoOpen {
                VStack(alignment: .leading, spacing: 6) {
                    Text(it.title).font(.system(size: FS.title, weight: .semibold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    kv("来自", it.owner)
                    if !it.chatTitle.isEmpty { kv("所在对话", it.chatTitle) }
                    if !it.status.isEmpty { kv("当前状态", OrcaSource.statusName(it.status)) }
                    if !it.summary.isEmpty { kv("说明", it.summary) }
                    if !it.doneMeans.isEmpty { kv("做完标准", it.doneMeans) }
                    if !it.links.isEmpty {
                        head("关联的东西").padding(.top, 4)
                        ForEach(Array(it.links.enumerated()), id: \.offset) { _, l in linkRow(l) }
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    func kv(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(k).font(.system(size: FS.small + 1)).foregroundStyle(Color(white: 0.5)).frame(width: 72, alignment: .leading)
            text(v)
        }
    }

    func linkRow(_ l: TodoLink) -> some View {
        HStack(alignment: .top, spacing: 6) {
            if let u = l.url, let url = URL(string: u) {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text(l.label).font(.system(size: FS.body)).foregroundStyle(accent).underline().multilineTextAlignment(.leading)
                }.buttonStyle(.plain).help("用浏览器打开")
            } else { text(l.label) }
            if let st = l.state { TodoBadge(text: st, fg: Color(white: 0.7), bg: Color(white: 0.2)) }
        }
    }

    @ViewBuilder func footer(_ it: TodoItem) -> some View {
        HStack(spacing: 8) {
            if todo.details[it.id]?.openTarget != nil {
                Button { todo.openInSource(it) } label: {
                    Text("在 Orca 里打开").font(.system(size: FS.body, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 6)
                        .foregroundStyle(.white).background(accent, in: Capsule())
                }.buttonStyle(.plain)
            }
            if let e = todo.openError { Text(e).font(.system(size: FS.small)).foregroundStyle(warnRed).lineLimit(2) }
            Spacer()
        }
    }
}

// MARK: - 简单的 Markdown 显示：标题、列表、加粗、行内代码、代码块、引用

struct MarkdownView: View {
    var text: String
    var size: CGFloat = 14

    enum Block { case heading(Int, String), bullet(Int, String, String), code(String), quote(String), para(String), rule }

    static func parse(_ src: String) -> [Block] {
        var out: [Block] = []
        var code: [String]? = nil
        var para: [String] = []
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] } }
        for raw in src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if t.isEmpty { flush(); continue }
            if t.hasPrefix("---") && t.allSatisfy({ $0 == "-" }) { flush(); out.append(.rule); continue }
            if let h = t.firstIndex(where: { $0 != "#" }), t.hasPrefix("#"), t[h] == " ", t.distance(from: t.startIndex, to: h) <= 6 {
                flush(); out.append(.heading(t.distance(from: t.startIndex, to: h), String(t[t.index(after: h)...]))); continue
            }
            let indent = raw.prefix { $0 == " " }.count / 2
            if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") {
                flush(); out.append(.bullet(indent, "•", String(t.dropFirst(2)))); continue
            }
            if let dot = t.firstIndex(of: "."), dot != t.startIndex, t[t.startIndex..<dot].allSatisfy(\.isNumber),
               t.index(after: dot) < t.endIndex, t[t.index(after: dot)] == " " {
                flush(); out.append(.bullet(indent, String(t[t.startIndex...dot]), String(t[t.index(dot, offsetBy: 2)...]))); continue
            }
            if t.hasPrefix("> ") { flush(); out.append(.quote(String(t.dropFirst(2)))); continue }
            if t.hasPrefix("|") { flush(); out.append(.code(t)); continue }
            para.append(t)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, b in block(b) }
        }.textSelection(.enabled)
    }

    @ViewBuilder func block(_ b: Block) -> some View {
        switch b {
        case .heading(let l, let t):
            Text(Self.inline(t)).font(.system(size: size + (l <= 1 ? 3 : (l == 2 ? 2 : 1)), weight: .bold)).padding(.top, 4)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let ind, let m, let t):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(m).font(.system(size: size)).foregroundStyle(Color(white: 0.6))
                Text(Self.inline(t)).font(.system(size: size)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, CGFloat(ind) * 16)
        case .code(let c):
            Text(c).font(.system(size: size - 1, design: .monospaced)).foregroundStyle(Color(white: 0.85))
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 8)).fixedSize(horizontal: false, vertical: true)
        case .quote(let t):
            Text(Self.inline(t)).font(.system(size: size)).foregroundStyle(Color(white: 0.7)).lineSpacing(3)
                .padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color(white: 0.3)).frame(width: 3) }
                .fixedSize(horizontal: false, vertical: true)
        case .para(let t):
            Text(Self.inline(t)).font(.system(size: size)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider().overlay(Color(white: 0.25))
        }
    }
}
