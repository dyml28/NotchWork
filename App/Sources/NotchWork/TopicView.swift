import SwiftUI

// MARK: - 主题卡片页：对话 / 待测都用这一个

struct TopicBoard: View {
    var kind: TopicKind
    @ObservedObject var model: NotchModel
    /// 对话页上方选了某个分组时只看这组
    var focus: String? = nil
    /// 展开某个对话时显示原来的逐条卡片（带「回复」「回到对话」）
    var convRow: (Conv) -> AnyView
    @ObservedObject private var ts = TopicStore.shared
    @ObservedObject private var store = Store.shared
    @ObservedObject private var pending = PendingStore.shared

    var body: some View {
        let all = ts.items(kind).filter { focus == nil || $0.conv?.work == focus }
        let byKey = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let cards = ts.cards(kind).map { ($0, $0.items.compactMap { byKey[$0] }) }.filter { !$0.1.isEmpty }
        let placed = Set(cards.flatMap { $0.1.map { $0.key } })
        let loose = all.filter { !placed.contains($0.key) }
        VStack(alignment: .leading, spacing: 8) {
            statusLine(cards.count, loose.count)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if all.isEmpty { Text(kind == .conv ? "没有进行中的对话" : "没有待测的").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(cards, id: \.0.id) { c, its in TopicCardView(card: c, items: its, model: model, convRow: convRow) }
                    if !loose.isEmpty {
                        Text(cards.isEmpty ? "下面按逐条显示" : "还没归进卡片的 \(loose.count) 条")
                            .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).padding(.top, 4)
                        ForEach(loose) { it in raw(it) }
                    }
                }
            }
        }
    }

    @ViewBuilder func raw(_ it: TopicItem) -> some View {
        if let c = it.conv { convRow(c) } else if let p = it.pending { PendingRow(it: p) }
    }

    func statusLine(_ n: Int, _ loose: Int) -> some View {
        HStack(spacing: 6) {
            if ts.running.contains(kind) {
                ProgressView().controlSize(.mini)
                Text(n == 0 ? "本机 AI 正在归成主题卡片…" : "本机 AI 正在把新进来的归进卡片…")
            } else if let e = ts.error(kind) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(red: 1, green: 0.75, blue: 0.4))
                Text("归类没成：\(e)" + (loose > 0 ? "，没归进去的按逐条显示" : "")).lineLimit(1).foregroundStyle(Color(red: 1, green: 0.75, blue: 0.4))
            } else {
                Text("\(n) 张主题卡片" + (loose > 0 ? " · \(loose) 条等归类" : ""))
            }
            Spacer(minLength: 6)
            if !ts.running.contains(kind) {
                Button(ts.error(kind) != nil ? "重试" : "重新归类") { Task { await ts.sync(kind, force: true) } }
                    .buttonStyle(.plain).foregroundStyle(Color(white: 0.6)).help("让本机 AI 把这一页全部重新归一次")
            }
        }.font(.system(size: FS.small)).foregroundStyle(.secondary)
    }
}

// MARK: - 一张主题卡片

struct TopicCardView: View {
    var card: TopicCard
    var items: [TopicItem]
    @ObservedObject var model: NotchModel
    var convRow: (Conv) -> AnyView
    @ObservedObject private var ts = TopicStore.shared

    private let accent = Color(red: 0.78, green: 0.72, blue: 1)

    var body: some View {
        let d = ts.drafts[card.id]
        let me = items.filter { $0.conv?.waitingMe == true }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(card.title).font(.system(size: FS.title, weight: .semibold)).lineLimit(1)
                Text("\(items.count) 条" + (card.kind == .conv && me > 0 ? " · 等我 \(me)" : ""))
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
                Spacer(minLength: 4)
                if d == nil {
                    Button { ts.setDraft(card.id, TopicDraft()); model.onWantKey() } label: {
                        Text(card.kind == .conv ? "一起回复" : "回复测试结果").font(.system(size: FS.button)).padding(.vertical, 4).padding(.horizontal, 10)
                            .foregroundStyle(.white).background(Color(red: 0.49, green: 0.36, blue: 0.96), in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain).help("写一段话，AI 拆给卡片里的各条，确认后才发")
                }
            }
            .contentShape(Rectangle())
            .quoteMenu { [card, items] in .topic(card, items: items) }
            if !card.summary.isEmpty {
                Text(card.summary).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.82)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .quoteMenu { [card, items] in .topic(card, items: items) }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.1.key) { i, it in line(i + 1, it) }
            }
            if let b = card.sent.first { sentView(b) }
            if let d { TopicReplyBox(card: card, items: items, draft: d, model: model) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.12, green: 0.11, blue: 0.15), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(accent.opacity(0.18), lineWidth: 1))
    }

    func key(_ it: TopicItem) -> String { "tp:" + card.id + ":" + it.key }

    /// 编号一行；点开回到原来的逐条卡片
    @ViewBuilder func line(_ n: Int, _ it: TopicItem) -> some View {
        let open = model.expanded.contains(key(it))
        VStack(alignment: .leading, spacing: 6) {
            Button { withAnimation(.easeOut(duration: 0.15)) { model.toggleExpand(key(it)) } } label: {
                HStack(spacing: 8) {
                    Text("\(n)").font(.system(size: FS.small, weight: .semibold)).frame(width: 20, height: 20)
                        .foregroundStyle(accent).background(accent.opacity(0.15), in: Circle())
                    if let c = it.conv { whoBadge(c, dark: true, fs: FS.small) }
                    else if let p = it.pending { AgeTag(minutes: p.minutes, dayOnly: p.dayOnly) }
                    Text(it.title).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.9)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.45))
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(open ? "收起" : "展开看原来的这一条")
            .quoteMenu { [it, card, items] in
                if let c = it.conv { return .conv(c) }
                if let p = it.pending { return .pending(p) }
                return .topic(card, items: items)
            }
            if open {
                if let c = it.conv { convRow(c) } else if let p = it.pending { PendingRow(it: p) }
            }
        }
    }

    func sentView(_ b: TopicSentBatch) -> some View {
        let t = DateFormatter.localizedString(from: b.at, dateStyle: .none, timeStyle: .short)
        let to = b.list.filter { $0.to != "勾掉" }.map { $0.to }
        let ticked = b.list.filter { $0.to == "勾掉" && $0.ok }.count
        let miss = b.list.filter { $0.to == "勾掉" && !$0.ok }.count
        var s = t + " "
        if !to.isEmpty { s += "已发给：" + to.map { "「\(TopicStore.clip($0, 18))」" }.joined(separator: "、") }
        if ticked > 0 { s += (to.isEmpty ? "" : "；") + "勾掉 \(ticked) 条待测" }
        if miss > 0 { s += "；\(miss) 条没对上清单原文，没勾" }
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "paperplane").font(.system(size: FS.iconSmall))
            Text(s).fixedSize(horizontal: false, vertical: true)
        }.font(.system(size: FS.small)).foregroundStyle(Color(red: 0.5, green: 0.85, blue: 0.65))
    }
}

// MARK: - 卡片上的回复：写一段话 → AI 拆分 → 预览（可改、可删、可换对话）→ 确认发出

struct TopicReplyBox: View {
    var card: TopicCard
    var items: [TopicItem]
    var draft: TopicDraft
    @ObservedObject var model: NotchModel
    @ObservedObject private var ts = TopicStore.shared
    @ObservedObject private var rs = ReplyStore.shared
    private var text: String { ts.drafts[card.id]?.text ?? "" }
    private var textB: Binding<String> {
        Binding(get: { ts.drafts[card.id]?.text ?? "" }, set: { v in var d = ts.draft(card.id); d.text = v; ts.setDraft(card.id, d) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch draft.phase {
            case .composing: composer
            case .splitting:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("本机 AI 正在拆成发给各条的话…").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
                    Spacer()
                    btn("取消") { ts.setDraft(card.id, nil) }
                }
                Text("你写的：" + draft.text).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(2)
            case .preview, .sending: preview
            }
        }
        .padding(10)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    var hint: String {
        card.kind == .conv ? "一段话回这张卡片里的几条，比如「1 按方案二做；3 先别合，等我看完」"
                           : "比如「1、3 测完了；2 有问题：拖动后还会闪一下」"
    }

    var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                ReplyTextField(text: textB, dark: true, onSubmit: { go() }, onAttach: { _ in })
                    .frame(height: 76)
                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
                if text.isEmpty {
                    Text(hint).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).padding(.leading, 6).allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                btn("让 AI 拆分", prominent: true, disabled: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { go() }
                btn("收起") { ts.setDraft(card.id, nil) }
                Text("先给你看拆成了什么，确认后才发").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
            }
        }
    }

    func go() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Task { await ts.split(card.id, text: t) }
    }

    // MARK: 预览
    var preview: some View {
        let parts = draft.parts
        let blocked = parts.filter { ts.blockReason($0) != nil }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars").foregroundStyle(Color(red: 0.78, green: 0.72, blue: 1))
                Text("AI 拆成了 \(parts.count) 条，确认后才发").font(.system(size: FS.body, weight: .semibold))
                Spacer()
            }
            if !draft.note.isEmpty { Text(draft.note).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.75, blue: 0.4)) }
            Text("你写的：" + draft.text).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(3).textSelection(.enabled)
            if parts.isEmpty { Text("一条也没拆出来，点「改原话」重写一下").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)) }
            ForEach(parts) { p in partRow(p) }
            HStack(spacing: 8) {
                let n = parts.count - blocked
                btn(confirmTitle(parts), prominent: true, disabled: parts.isEmpty || blocked > 0 || draft.phase == .sending) {
                    ts.confirm(card.id)
                }
                btn("改原话") { var d = draft; d.phase = .composing; ts.setDraft(card.id, d) }
                btn("取消") { ts.setDraft(card.id, nil) }
                if blocked > 0 { Text("还有 \(blocked) 条发不了：选发给谁或删掉").font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
                else if n > 0 { Text("Kiro 对话后台回复，Orca 发到原聊天，灵基发到原会话").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)).lineLimit(1) }
            }
        }
    }

    func confirmTitle(_ ps: [TopicPart]) -> String {
        let send = Set(ps.filter { $0.action != .done }.compactMap { $0.conv }).count
        let tick = ps.filter { $0.action == .done }.count
        var s: [String] = []
        if send > 0 { s.append("发给 \(send) 个对话") }
        if tick > 0 { s.append("勾掉 \(tick) 条") }
        return "确认：" + (s.isEmpty ? "发出" : s.joined(separator: "、"))
    }

    func itemNo(_ key: String?) -> String {
        guard let key, let i = items.firstIndex(where: { $0.key == key }) else { return "" }
        return "第 \(i + 1) 条"
    }
    func itemTitle(_ key: String?) -> String { items.first { $0.key == key }?.title ?? "" }

    @ViewBuilder func partRow(_ p: TopicPart) -> some View {
        let why = ts.blockReason(p)
        let warn = Color(red: 1, green: 0.75, blue: 0.4)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                switch p.action {
                case .done:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(red: 0.5, green: 0.85, blue: 0.65))
                    Text("勾掉 \(itemNo(p.item))：").font(.system(size: FS.body))
                    itemMenu(p)
                case .issue:
                    Image(systemName: "exclamationmark.bubble").foregroundStyle(warn)
                    Text(p.item == nil ? "问题" : "\(itemNo(p.item)) 有问题").font(.system(size: FS.body))
                    if p.item == nil || p.unclear { itemMenu(p) }
                    Text("发给").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6))
                    convMenu(p)
                case .reply:
                    Text("发给").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.6))
                    convMenu(p)
                }
                Spacer(minLength: 4)
                Button { remove(p) } label: { Image(systemName: "xmark").font(.system(size: FS.iconSmall, weight: .semibold)).foregroundStyle(Color(white: 0.5)) }
                    .buttonStyle(.plain).help("删掉这一条，不发")
            }
            if p.action != .done {
                TextField("要发的话", text: binding(p), axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: FS.body)).lineLimit(1...6)
                    .padding(6).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
            }
            if p.unclear { Text("这句 AI 拆不清是对谁说的，请选一下" + (p.action == .issue ? "是哪一条、发给哪个对话" : "发给哪个对话")).font(.system(size: FS.small)).foregroundStyle(warn) }
            if let why, !(p.unclear && p.conv == nil) { Text(why).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
        }
        .padding(8)
        .background(p.unclear ? warn.opacity(0.10) : Color(white: 0.12), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.unclear ? warn.opacity(0.6) : .clear, lineWidth: 1))
        .task(id: p.conv) { if let id = p.conv, let c = ts.convById(id) { await rs.refresh(c, cached: true) } }
    }

    func update(_ p: TopicPart, _ f: (inout TopicPart) -> Void) {
        var d = ts.draft(card.id)
        guard let i = d.parts.firstIndex(where: { $0.id == p.id }) else { return }
        f(&d.parts[i]); ts.setDraft(card.id, d)
    }
    func remove(_ p: TopicPart) { var d = ts.draft(card.id); d.parts.removeAll { $0.id == p.id }; ts.setDraft(card.id, d) }
    func binding(_ p: TopicPart) -> Binding<String> {
        Binding(get: { ts.drafts[card.id]?.parts.first { $0.id == p.id }?.text ?? "" },
                set: { v in update(p) { $0.text = v } })
    }

    /// 能发去的对话：卡片里的排前面，再是别的
    var targets: (inCard: [Conv], others: [Conv]) {
        if card.kind == .conv {
            let mine = items.compactMap { $0.conv }
            let ids = Set(mine.map { $0.id })
            return (mine, Store.shared.sorted(Store.shared.open.filter { !ids.contains($0.id) }))
        }
        let cand = ts.issueCandidates(card)
        let linked = Set(items.compactMap { $0.pending?.convId })
        return (cand.filter { linked.contains($0.id) }, cand.filter { !linked.contains($0.id) })
    }

    func convMenu(_ p: TopicPart) -> some View {
        let t = targets
        let name = p.conv.flatMap { ts.convById($0)?.title }
        return Menu {
            if !t.inCard.isEmpty {
                Section(card.kind == .conv ? "这张卡片里的" : "这些待测项的对话") {
                    ForEach(Array(t.inCard.enumerated()), id: \.1.id) { i, c in
                        Button((card.kind == .conv ? "\(i + 1). " : "") + c.title) { update(p) { $0.conv = c.id; $0.unclear = false } }
                    }
                }
            }
            Section("别的对话") {
                ForEach(t.others.prefix(30)) { c in Button(c.title) { update(p) { $0.conv = c.id; $0.unclear = false } } }
            }
        } label: {
            Text(name.map { "「\(TopicStore.clip($0, 22))」" } ?? "选一个对话…").font(.system(size: FS.body))
                .foregroundStyle(name == nil ? Color(red: 1, green: 0.75, blue: 0.4) : Color(red: 0.78, green: 0.72, blue: 1))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
    }

    func itemMenu(_ p: TopicPart) -> some View {
        let name = p.item.map { itemTitle($0) }
        return Menu {
            ForEach(Array(items.enumerated()), id: \.1.key) { i, it in
                Button("\(i + 1). " + TopicStore.clip(it.title, 40)) {
                    update(p) { $0.item = it.key; if $0.action == .issue, let cid = it.pending?.convId { $0.conv = cid } }
                }
            }
        } label: {
            Text(name.map { TopicStore.clip($0, 26) } ?? "选是哪一条…").font(.system(size: FS.body))
                .foregroundStyle(name == nil ? Color(red: 1, green: 0.75, blue: 0.4) : Color(white: 0.85))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
    }

    func btn(_ t: String, prominent: Bool = false, disabled: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: FS.button)).padding(.vertical, 4).padding(.horizontal, 10)
                .foregroundStyle(prominent ? Color.white : Color(white: 0.8))
                .background(prominent ? Pal.blue : Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
                .opacity(disabled ? 0.4 : 1)
        }.buttonStyle(.plain).disabled(disabled)
    }
}
