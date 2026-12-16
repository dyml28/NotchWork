import SwiftUI

// MARK: - 「已挂 N 天」标记：超过 1 天黄色，超过 3 天红色

struct AgeTag: View {
    var minutes: Double
    var dayOnly = false
    var body: some View {
        let lv = Age.level(minutes)
        let fg: Color = lv == 2 ? Color(red: 1, green: 0.5, blue: 0.5) : (lv == 1 ? Color(red: 1, green: 0.82, blue: 0.4) : Color(white: 0.6))
        let bg: Color = lv == 2 ? Color(red: 0.33, green: 0.12, blue: 0.13) : (lv == 1 ? Color(red: 0.30, green: 0.23, blue: 0.07) : Color(white: 0.15))
        Text(Age.label(minutes, dayOnly: dayOnly))
            .font(.system(size: FS.small)).lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 待测列表

struct PendingList: View {
    @ObservedObject var pending = PendingStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Text("待测 \(pending.items.count) 件")
                if pending.overdue > 0 { Text("· \(pending.overdue) 件超过 3 天").foregroundStyle(Color(red: 1, green: 0.54, blue: 0.54)) }
            }.font(.system(size: FS.small)).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if pending.items.isEmpty { Text("没有待测的").font(.system(size: FS.body)).foregroundStyle(.secondary) }
                    ForEach(pending.items) { it in PendingRow(it: it) }
                }
            }
        }
    }
}

/// 待测的一条：挂了多久 + 说明（主题卡片里展开时也用这个）
struct PendingRow: View {
    var it: PendingItem
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AgeTag(minutes: it.minutes, dayOnly: it.dayOnly)
            Text(it.text).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .quoteMenu { [it] in .pending(it) }
        .overlay(alignment: .leading) {
            if Age.level(it.minutes) == 2 { RoundedRectangle(cornerRadius: 2).fill(Color(red: 1, green: 0.42, blue: 0.42)).frame(width: 3).padding(.vertical, 4) }
            else if Age.level(it.minutes) == 1 { RoundedRectangle(cornerRadius: 2).fill(Color(red: 1, green: 0.78, blue: 0.3)).frame(width: 3).padding(.vertical, 4) }
        }
    }
}

// MARK: - 「今晚小结」入口

struct DigestEntry: View {
    @ObservedObject var engine = DigestEngine.shared
    var open: () -> Void
    /// 只在最近一晚（今天或昨晚）的整理真的收起或合并了东西时才显示
    static func counts(_ r: DigestRecord?, now: Date = Date()) -> (merged: Int, collapsed: Int)? {
        guard let r else { return nil }
        let today = dayFmt.string(from: now)
        let yesterday = dayFmt.string(from: Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now)
        guard r.date == today || r.date == yesterday else { return nil }
        let m = r.merged.filter { !$0.undone }.count, c = r.collapsed.filter { !$0.undone }.count
        return m + c > 0 ? (m, c) : nil
    }
    var body: some View {
        if let n = Self.counts(engine.latest) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: "moon.stars").font(.system(size: FS.iconSmall))
                    Text("今晚小结").font(.system(size: FS.small, weight: .semibold))
                    Text([n.collapsed > 0 ? "收起 \(n.collapsed) 个对话" : nil, n.merged > 0 ? "合并 \(n.merged) 条待测" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: FS.iconSmall)).foregroundStyle(Color(white: 0.45))
                }
                .padding(.vertical, 6).padding(.horizontal, 12)
                .foregroundStyle(Color(red: 0.78, green: 0.72, blue: 1))
                .background(Color(red: 0.49, green: 0.36, blue: 0.96).opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain)
        }
    }
}

// MARK: - 小结弹窗：全文、撤销

struct DigestDetailView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var engine = DigestEngine.shared
    @ObservedObject var pending = PendingStore.shared
    @ObservedObject var store = Store.shared
    @State private var undoMsg = ""

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    func section(_ t: String) -> some View {
        Text(t).font(.system(size: FS.title, weight: .semibold)).padding(.top, 6)
    }
    func para(_ t: String, _ c: Color = Color(white: 0.85)) -> some View {
        Text(t).font(.system(size: FS.body)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    func small(_ t: String) -> some View {
        Text(t).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).fixedSize(horizontal: false, vertical: true)
    }
    func btn(_ t: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: FS.button)).padding(.horizontal, 11).padding(.vertical, 5)
                .foregroundStyle(Color(white: 0.85)).background(Color(white: 0.2), in: Capsule())
        }.buttonStyle(.plain)
    }

    var body: some View {
        ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "moon.stars")
                    Text("今晚小结").font(.system(size: FS.title, weight: .semibold))
                    if let r = engine.latest { Text(r.ranAt).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)) }
                    Spacer()
                    btn("关闭") { close() }.help("关闭（Esc）")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
            .padding(14).padding(.top, 4)
            .foregroundStyle(.white)
        }
    }

    @ViewBuilder var content: some View {
        if !engine.note.isEmpty { small("最近一次：" + engine.note) }
        if let r = engine.latest {
            if !r.summary.isEmpty { para(r.summary) }
            if !r.collapsed.isEmpty {
                section("收起的对话")
                ForEach(r.collapsed, id: \.conv) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        para(DigestEngine.collapseText(c))
                        small(c.reason)
                        if c.undone { small("已撤销，恢复成进行中") } else { btn("撤销收起") { engine.undoCollapse(c.conv) } }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !r.merged.isEmpty || !r.removed.isEmpty {
                section("待测项整合")
                ForEach(r.merged, id: \.newLine) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        para(Checklist.parse(m.newLine).body)
                        small("合成一条，替代了清单里的 \(m.oldLines.count) 行" + (m.note.isEmpty ? "" : "（\(m.note)）"))
                        ForEach(m.oldLines, id: \.self) { o in small("原：" + Checklist.parse(o).body) }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(r.removed, id: \.line) { x in
                    VStack(alignment: .leading, spacing: 4) {
                        para("移除：" + Checklist.parse(x.line).body, Color(white: 0.7))
                        small(x.reason)
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 10) {
                    if r.fileHashAfter != nil && !r.checklistUndone { btn("撤销这次对待测试清单的改写") { undoMsg = engine.undoChecklist() } }
                    else if r.checklistUndone { small("清单的改写已撤销") }
                    if let b = r.backup { small("备份：" + (b as NSString).lastPathComponent) }
                }
                if !undoMsg.isEmpty { small(undoMsg) }
            }
            if let mm = r.memMerged, !mm.isEmpty {
                section("记忆整合")
                ForEach(mm, id: \.log) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        para(m.text)
                        small(m.group + " · " + (m.olds.count > 1 ? "合成一条，替代了 \(m.olds.count) 条" : "精简了一条") + (m.reason.isEmpty ? "" : "：" + m.reason))
                        ForEach(m.olds, id: \.self) { o in small("原：" + Store.brief(o, 120)) }
                        if m.undone { small("已撤销，恢复成原来的几条") } else { btn("撤销这次合并") { engine.undoMemMerge(m.log) } }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !r.unmatched.isEmpty {
                section("没对上原文、没动的")
                ForEach(r.unmatched, id: \.self) { u in small(u) }
            }
        } else {
            para("还没有整理过。每晚 23:00 自动整理一次，也可以在设置里点「现在整理一次」。", Color(white: 0.6))
        }
        section("现在还没处理的")
        let rest = Array(pending.items.prefix(8))
        if rest.isEmpty { small("没有待测的") }
        ForEach(rest) { it in
            HStack(alignment: .top, spacing: 8) {
                AgeTag(minutes: it.minutes, dayOnly: it.dayOnly)
                Text(it.text).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85)).lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        let waiting = store.remindList().sorted { $0.why < $1.why }.prefix(6)
        if !waiting.isEmpty {
            section("等我的对话")
            ForEach(Array(waiting), id: \.conv.id) { x in
                let c = x.conv
                HStack(alignment: .top, spacing: 8) {
                    Badge(text: x.why.label, fg: x.why.fg, bg: x.why.bg, fs: FS.small)
                    Text(c.title).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.85)).lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
