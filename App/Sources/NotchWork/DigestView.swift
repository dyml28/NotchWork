import SwiftUI

// MARK: - 「已挂 N 天」标记：超过 1 天黄色，超过 3 天红色

struct AgeTag: View {
    var minutes: Double
    var body: some View {
        let lv = Age.level(minutes)
        let fg: Color = lv == 2 ? Color(red: 1, green: 0.5, blue: 0.5) : (lv == 1 ? Color(red: 1, green: 0.82, blue: 0.4) : Color(white: 0.6))
        let bg: Color = lv == 2 ? Color(red: 0.33, green: 0.12, blue: 0.13) : (lv == 1 ? Color(red: 0.30, green: 0.23, blue: 0.07) : Color(white: 0.15))
        Text(Age.label(minutes))
            .font(.system(size: FS.small)).lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(fg).background(bg, in: RoundedRectangle(cornerRadius: 6))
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
        let m = (r.memMerged ?? []).filter { !$0.undone }.count, c = r.collapsed.filter { !$0.undone }.count
        return m + c > 0 ? (m, c) : nil
    }
    var body: some View {
        if let n = Self.counts(engine.latest) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: "moon.stars").font(.system(size: FS.iconSmall))
                    Text("今晚小结").font(.system(size: FS.small, weight: .semibold))
                    Text([n.collapsed > 0 ? "收起 \(n.collapsed) 个对话" : nil, n.merged > 0 ? "合并 \(n.merged) 处记忆" : nil].compactMap { $0 }.joined(separator: " · "))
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
    @ObservedObject var store = Store.shared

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
        } else {
            para("还没有整理过。每晚 23:00 自动整理一次，也可以在设置里点「现在整理一次」。", Color(white: 0.6))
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
