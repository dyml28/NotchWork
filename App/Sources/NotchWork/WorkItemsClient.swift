import AppKit
import SwiftUI

// MARK: - 客户端「工作项」页：弹窗里不显示的已归档工作项在这里看
// 两个分段：进行中（和弹窗一样，没归档的）、已归档；搜索框搜标题和编号，搜的时候两边一起搜，归档的标「已归档」。
// 只看不改：同步、一键执行还在弹窗的「工作项」页签里做。

struct WorkItemsClientView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var store = WorkItemStore.shared
    @State private var showArchived: Bool
    @State private var query: String

    init(archived: Bool = false, query: String = "") {
        _showArchived = State(initialValue: archived)
        _query = State(initialValue: query)
    }

    var body: some View {
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let list = WorkItemJudge.sort(searching ? store.items.filter { $0.matches(query) } : (showArchived ? store.archived : store.visible))
        VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: cz(10)) {
                SegTabs(items: [(false, "进行中 \(store.visible.count)"), (true, "已归档 \(store.archived.count)")], selection: $showArchived)
                    .opacity(searching ? 0.5 : 1)
                HStack(spacing: cz(6)) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜标题或编号（进行中和已归档一起搜）", text: $query).textFieldStyle(.plain).font(UI.body)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain) }
                }
                .padding(.horizontal, cz(9)).frame(height: cz(26)).frame(maxWidth: cz(320))
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: UI.chipRadius, style: .continuous))
                Spacer()
            }.padding(.horizontal, UI.pad)
            Text(showArchived && !searching
                 ? "已完成、代码已经提交或合入、Linky 里超过 7 天没有任何处理的自动归档，弹窗里不显示。之后再有处理或变回没做完，会自动回到弹窗。"
                 : "和弹窗「工作项」页签一样的列表；同步和一键执行在弹窗里做。")
                .font(UI.meta).foregroundStyle(.secondary).padding(.horizontal, UI.pad)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: UI.row) {
                    if store.result == nil { ClientEmptyState(icon: "arrow.triangle.2.circlepath", title: "尚未同步工作项", hint: "在桌宠弹窗的「工作项」页点击「同步」。") }
                    else if list.isEmpty { ClientEmptyState(icon: "checklist", title: searching ? "没搜到「\(query)」" : (showArchived ? "没有归档的工作项" : "没有要跟的工作项")) }
                    ForEach(WorkItemJudge.groups(list), id: \.workspace) { g in
                        SectionTitle(t: g.workspace, sub: "\(g.list.count)")
                        ForEach(g.list) { WorkItemClientRow(item: $0, archived: $0.archived()) }
                    }
                }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
            }
        }
    }
}

struct WorkItemClientRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var item: WorkItem
    var archived: Bool

    static func typeColor(_ t: String) -> Color {
        switch t { case "缺陷": .red; case "用户故事": .teal; case "需求": .purple; default: .gray }
    }
    static func verdictColor(_ v: String) -> Color {
        switch v { case "已完成": .green; case "开发中": .blue; case "未开始": .orange; default: .gray }
    }

    func tag(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: cz(11), weight: .medium)).lineLimit(1).fixedSize()
            .padding(.horizontal, cz(6)).padding(.vertical, cz(1))
            .foregroundStyle(c).background(c.opacity(0.14), in: RoundedRectangle(cornerRadius: cz(5)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: cz(4)) {
            HStack(spacing: cz(6)) {
                Text(item.title).font(.system(size: cz(13), weight: .medium)).lineLimit(1)
                Spacer(minLength: cz(6))
                if archived { tag("已归档", .gray) }
                if !item.typeName.isEmpty { tag(item.typeName, Self.typeColor(item.typeName)) }
                tag(item.verdict, Self.verdictColor(item.verdict))
                if let sc = item.score { tag("\(sc) 分", item.ready(WorkItemJudge.threshold) ? .green : .orange) }
            }
            Text(item.summary ?? item.reason).font(UI.body).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: cz(6)) {
                Button {
                    if let u = URL(string: item.url), !item.url.isEmpty { NSWorkspace.shared.open(u) }
                } label: {
                    HStack(spacing: cz(2)) { Text(item.code); Image(systemName: "arrow.up.right").font(.system(size: cz(9), weight: .semibold)) }
                        .font(UI.meta).foregroundStyle(UI.accent)
                }.buttonStyle(.plain).help("在浏览器打开 Linky 里这条工作项")
                Text(([item.status] + (item.updatedAt.map { ["最近更新 " + $0] } ?? []) + (item.mine ? ["我处理"] : []) + (item.created ? ["我提的"] : []))
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(UI.meta).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .uiCard(padding: cz(10))
        .quoteMenu { .workItem(item) }
    }
}
