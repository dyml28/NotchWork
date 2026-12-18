import AppKit
import SwiftUI

private let accent = Color(red: 0.49, green: 0.36, blue: 0.96)
private let warnRed = Color(red: 1, green: 0.54, blue: 0.54)
private let linkColor = Color(red: 0.62, green: 0.55, blue: 1)
private let rowBg = Color(red: 0.10, green: 0.10, blue: 0.11)

/// 结论的颜色
func verdictColors(_ v: String) -> (fg: Color, bg: Color) {
    switch v {
    case "已完成": return (Color(red: 0.45, green: 0.85, blue: 0.62), Color(red: 0.08, green: 0.22, blue: 0.15))
    case "开发中": return (Color(red: 0.56, green: 0.69, blue: 1), Color(red: 0.11, green: 0.17, blue: 0.29))
    case "未开始": return (Color(red: 1, green: 0.75, blue: 0.4), Color(red: 0.27, green: 0.18, blue: 0.07))
    default: return (Color(white: 0.75), Color(white: 0.17))
    }
}

/// 信心分的颜色：达到阈值绿，没达到橙
func scoreColors(_ ready: Bool) -> (fg: Color, bg: Color) {
    ready ? (Color(red: 0.35, green: 0.92, blue: 0.6), Color(red: 0.06, green: 0.26, blue: 0.16))
          : (Color(red: 1, green: 0.68, blue: 0.35), Color(red: 0.30, green: 0.17, blue: 0.05))
}

/// 列表上方的筛选标签
enum WorkItemFilter: String, CaseIterable {
    case all = "全部", mine = "我处理", created = "我提的", ready = "可一键执行", lacking = "要补信息"
    func match(_ i: WorkItem, _ t: Int) -> Bool {
        switch self {
        case .all: return true
        case .mine: return i.mine
        case .created: return i.created
        case .ready: return i.ready(t)
        case .lacking: return i.lacking(t)
        }
    }
}

/// 工作项类型标签的颜色：缺陷红、用户故事青、需求紫，其他（任务等）灰
func typeColors(_ t: String) -> (fg: Color, bg: Color) {
    switch t {
    case "缺陷": return (Color(red: 1, green: 0.55, blue: 0.62), Color(red: 0.32, green: 0.10, blue: 0.14))
    case "用户故事": return (Color(red: 0.42, green: 0.86, blue: 0.92), Color(red: 0.06, green: 0.22, blue: 0.26))
    case "需求": return (Color(red: 0.78, green: 0.66, blue: 1), Color(red: 0.21, green: 0.14, blue: 0.36))
    default: return (Color(white: 0.75), Color(white: 0.17))
    }
}

// MARK: - 「工作项」页签：上面「同步」、搜索、筛选标签和工作区标签，下面按工作区分组（组头点一下折叠），组内按进度排（开发中、未开始、判断不了、已完成），点一行就地展开详情
// 已归档的（已完成、代码上了、超过 7 天没处理）不列、不算页签数字；搜索时一起搜出来，标「已归档」

/// 小筛选标签（弹窗里共用）
struct WIChip: View {
    var text: String
    var on: Bool
    var act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(text).font(.system(size: FS.small, weight: on ? .semibold : .regular)).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .foregroundStyle(on ? Color.black : Color(white: 0.75))
                .background(on ? Color.white : Color(white: 0.14), in: Capsule())
        }.buttonStyle(.plain).fixedSize()
    }
}

struct WorkItemsTab: View {
    @ObservedObject var store: WorkItemStore
    /// 一键执行阈值：设置里改了，这里马上跟着变
    @AppStorage(WorkItemJudge.thresholdKey) private var threshold = 80
    /// 折叠了哪些工作区（一行一个名字），记住
    @AppStorage("workItemFolded") private var foldedRaw = ""
    @State private var filter: WorkItemFilter
    @State private var ws: String?
    @State private var query = ""
    @State private var open: String?

    init(store: WorkItemStore) {
        self.store = store
        _filter = State(initialValue: store.demoFilter ?? .all)
        _open = State(initialValue: store.demoOpen)
        _ws = State(initialValue: store.demoWorkspace)
        _query = State(initialValue: store.demoQuery ?? "")
    }

    var folded: Set<String> { Set(foldedRaw.split(separator: "\n").map(String.init)) }
    func toggleFold(_ w: String) {
        var f = folded
        if f.contains(w) { f.remove(w) } else { f.insert(w) }
        foldedRaw = f.sorted().joined(separator: "\n")
    }

    var body: some View {
        let t = WorkItemJudge.testThreshold ?? min(100, max(0, threshold))
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        // 平时只看没归档的；搜索时把归档的也带上
        let base = searching ? store.items.filter { $0.matches(query) } : store.visible
        let byFilter = base.filter { filter.match($0, t) }
        let shown = WorkItemJudge.sort(byFilter.filter { ws == nil || WorkItemJudge.wsName($0) == ws })
        let allGroups = WorkItemJudge.groups(byFilter)
        VStack(alignment: .leading, spacing: 8) {
            header
            if !store.items.isEmpty {
                searchField
                chips(base, t)
                if allGroups.count > 1 || ws != nil { wsChips(allGroups, total: byFilter.count) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if store.result == nil {
                        if !store.syncing {
                            Text("还没同步过。点「同步」查一次 Linky 里你处理的和你提的工作项，工作项 bot 会判断每条做到哪了，并给没做完的打信心分（AI 能不能直接做完）。")
                                .font(.system(size: FS.body)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else if store.items.isEmpty {
                        Text("没有要跟的工作项（已结束的不列）").font(.system(size: FS.body)).foregroundStyle(.secondary)
                    } else if shown.isEmpty {
                        Text(searching ? "没搜到「\(query)」（标题和编号里找，含已归档的）" : "这里没有工作项").font(.system(size: FS.body)).foregroundStyle(.secondary)
                    }
                    ForEach(WorkItemJudge.groups(shown), id: \.workspace) { g in
                        // 选了某个工作区或在搜索时都展开，不受折叠影响
                        let isFolded = ws == nil && !searching && folded.contains(g.workspace)
                        Button { if ws == nil && !searching { withAnimation(.easeOut(duration: 0.15)) { toggleFold(g.workspace) } } } label: {
                            HStack(spacing: 8) {
                                Text((isFolded ? "▸ " : "▾ ") + g.workspace).font(.system(size: FS.title, weight: .semibold)).lineLimit(1)
                                Text("\(g.list.count)").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.top, 4)
                        if !isFolded {
                            ForEach(g.list) { it in
                                WorkItemRow(item: it, threshold: t, expanded: open == it.code, store: store, archived: it.archived()) {
                                    withAnimation(.easeOut(duration: 0.15)) { open = open == it.code ? nil : it.code }
                                }
                            }
                        }
                    }
                    if let n = store.result?.notes.first(where: { !$0.isEmpty }) {
                        Text(n).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: FS.iconSmall)).foregroundStyle(Color(white: 0.5))
            TextField("搜标题或编号（已归档的也能搜到）", text: $query).textFieldStyle(.plain).font(.system(size: FS.body))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color(white: 0.45)) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    func chips(_ base: [WorkItem], _ t: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WorkItemFilter.allCases, id: \.self) { f in
                    WIChip(text: "\(f.rawValue) \(base.filter { f.match($0, t) }.count)", on: filter == f) { filter = f }
                }
            }
        }
    }

    /// 工作区标签：全部 + 每个工作区（条数跟着上面的筛选和搜索走）；再点一次选中的回到全部
    func wsChips(_ groups: [(workspace: String, list: [WorkItem])], total: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                WIChip(text: "全部工作区 \(total)", on: ws == nil) { ws = nil }
                ForEach(groups, id: \.workspace) { g in
                    WIChip(text: "\(g.workspace) \(g.list.count)", on: ws == g.workspace) { ws = ws == g.workspace ? nil : g.workspace }
                }
                if let w = ws, !groups.contains(where: { $0.workspace == w }) { WIChip(text: "\(w) 0", on: true) { ws = nil } }
            }
        }
    }

    @ViewBuilder var header: some View {
        HStack(spacing: 10) {
            Button { store.sync() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: FS.iconSmall, weight: .semibold))
                    Text(store.syncing ? "同步中" : "同步")
                }
                .font(.system(size: FS.button, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 5)
                .foregroundStyle(.white).background(store.syncing ? Color(white: 0.25) : accent, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).disabled(store.syncing)
            if store.syncing {
                ProgressView().controlSize(.small).scaleEffect(0.8)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(store.phase + (store.startedAt.map { " · 已用 \(Int(Date().timeIntervalSince($0))) 秒" } ?? ""))
                        .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).lineLimit(2)
                }
            } else if let r = store.result {
                Text(summary(r)).font(.system(size: FS.small)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        if let e = store.error, !store.syncing {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: FS.iconSmall))
                Text(e).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.font(.system(size: FS.small)).foregroundStyle(warnRed)
        }
    }

    func summary(_ r: WorkItemsResult) -> String {
        let f = DateFormatter(); f.dateFormat = Calendar.current.isDateInToday(r.syncedAt) ? "今天 HH:mm" : "MM-dd HH:mm"
        let ex = r.excluded.values.reduce(0, +)
        let ar = store.archived.count
        let left = [ex > 0 ? "已结束的 \(ex) 条" : nil, ar > 0 ? "已归档 \(ar) 条" : nil].compactMap { $0 }
        var s = "上次同步 \(f.string(from: r.syncedAt)) · \(r.items.count - ar) 条" + (left.isEmpty ? "" : "（" + left.joined(separator: "、") + "没列）")
        if let n = r.judgedNow { s += n > 0 ? " · 这次 AI 判断了 \(n) 条" : " · 都没变化，沿用上次的判断" }
        return s
    }
}

struct WorkItemRow: View {
    var item: WorkItem
    var threshold: Int
    var expanded: Bool
    @ObservedObject var store: WorkItemStore
    var archived = false
    var toggle: () -> Void
    @State private var hover = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) { head.contentShape(Rectangle()) }.buttonStyle(.plain)
                .quoteMenu { [item] in .workItem(item) }
            if expanded { detail.transition(.opacity) }
        }
        .padding(.vertical, 9).padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hover && !expanded ? Color(white: 0.13) : rowBg, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(expanded ? accent.opacity(0.6) : .clear, lineWidth: 1))
        .onHover { hover = $0 }
    }

    /// 一行：标题、类型、进度、分数，下面一句话结论
    var head: some View {
        let vc = verdictColors(item.verdict)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title).font(.system(size: FS.body, weight: .medium)).lineLimit(expanded ? 3 : 1)
                Spacer(minLength: 6)
                if archived { Badge(text: "已归档", fg: Color(white: 0.6), bg: Color(white: 0.2), fs: FS.small) }
                codeBadge
                if !item.typeName.isEmpty {
                    let tc = typeColors(item.typeName)
                    Badge(text: item.typeName, fg: tc.fg, bg: tc.bg, fs: FS.small)
                }
                Badge(text: item.verdict, fg: vc.fg, bg: vc.bg, fs: FS.small)
                scoreBadge
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(white: 0.45))
            }
            Text(line).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).lineLimit(expanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
            if let l = item.launch { launchLine(l) }
        }
    }

    /// 编号标签：灰色、等宽字，完整显示不被标题挤掉；点一下复制编号，标签上短暂显示「已复制」
    @ViewBuilder var codeBadge: some View {
        let code = item.code.trimmingCharacters(in: .whitespaces)
        if !code.isEmpty {
            Button {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Text(copied ? "已复制" : code)
                    .font(.system(size: FS.small, design: .monospaced)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .foregroundStyle(copied ? Color(red: 0.45, green: 0.85, blue: 0.62) : Color(white: 0.6))
                    .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 6))
            }.buttonStyle(.plain).help("点一下复制编号")
        }
    }

    @ViewBuilder var scoreBadge: some View {
        if let sc = item.score {
            let c = scoreColors(item.ready(threshold))
            Text("\(sc) 分").font(.system(size: FS.small, weight: .bold)).monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 1).foregroundStyle(c.fg).background(c.bg, in: RoundedRectangle(cornerRadius: 6))
                .help(item.ready(threshold) ? "达到一键执行阈值 \(threshold) 分" : "没达到一键执行阈值 \(threshold) 分")
        }
    }

    /// 行上那句话：没做完的写信心结论，做完的写进度依据
    var line: String {
        if let s = item.summary, !s.isEmpty { return s }
        return item.reason
    }

    func launchLine(_ l: WorkItemLaunch) -> some View {
        HStack(spacing: 5) {
            switch l.state {
            case "发起中": ProgressView().controlSize(.mini); Text("正在建 Build 任务并让本机 Build 执行…")
            case "失败": Image(systemName: "exclamationmark.triangle.fill"); Text("一键执行没成：" + l.error).fixedSize(horizontal: false, vertical: true)
            default:
                Image(systemName: "play.circle.fill")
                Text("已发起" + (l.task.isEmpty ? "" : " Build 任务 \(l.task)") + (l.progress.isEmpty ? "" : " · \(l.progress)"))
            }
        }
        .font(.system(size: FS.small)).lineLimit(2)
        .foregroundStyle(l.state == "失败" ? warnRed : Color(red: 0.56, green: 0.69, blue: 1))
    }

    /// 展开的详情：进度依据、五项得分、要补的信息或一键执行、依据要点、Linky 编号
    var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Color(white: 0.2))
            if item.summary != nil {
                label("进度", item.reason)
            }
            if let d = item.dims {
                HStack(spacing: 6) {
                    ForEach(Array(zip(WorkItemJudge.dims, d).enumerated()), id: \.offset) { _, x in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(x.0.name).font(.system(size: 11)).foregroundStyle(Color(white: 0.55)).lineLimit(1)
                            Text("\(x.1)/\(x.0.max)").font(.system(size: FS.small, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(Double(x.1) / Double(x.0.max) >= 0.8 ? Color(white: 0.9) : Color(red: 1, green: 0.68, blue: 0.35))
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color(white: 0.2))
                                    Capsule().fill(accent).frame(width: g.size.width * CGFloat(x.1) / CGFloat(max(1, x.0.max)))
                                }
                            }.frame(height: 3)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.07), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            if item.ready(threshold) {
                launchArea
            } else if let n = item.needs, !n.isEmpty, item.verdict != "已完成" {
                bullets("要补的信息", n, Color(red: 1, green: 0.75, blue: 0.4))
            }
            if let b = item.basis, !b.isEmpty { bullets("依据", b, Color(white: 0.6)) }
            if item.score == nil, item.verdict != "已完成", item.judged == false {
                Text("这条还没打分，下次同步会再判断").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
            }
            HStack(spacing: 8) {
                Button {
                    if let u = URL(string: item.url), !item.url.isEmpty { NSWorkspace.shared.open(u) }
                } label: {
                    HStack(spacing: 3) { Text(item.code); Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold)) }
                        .font(.system(size: FS.small, weight: .medium)).foregroundStyle(linkColor)
                }.buttonStyle(.plain).help("在浏览器打开 Linky 里这条工作项")
                Text(([item.status] + (item.mine ? ["我处理"] : []) + (item.created ? ["我提的"] : [])).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder var launchArea: some View {
        let l = item.launch
        HStack(spacing: 10) {
            if !["", "user_story", "bug"].contains(item.type) {
                Text("分数够了，但 Build 任务只能给用户故事或缺陷建：把它拆成用户故事后再一键执行").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
                    .fixedSize(horizontal: false, vertical: true)
            } else if l?.state == "已发起" {
                Button { store.refreshLaunch(item.code) } label: {
                    Label("查进度", systemImage: "arrow.clockwise").font(.system(size: FS.small))
                }.buttonStyle(.plain).foregroundStyle(linkColor)
            } else {
                Button { store.launch(item.code) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill").font(.system(size: 11, weight: .bold))
                        Text(l?.state == "失败" ? "再试一次" : "一键执行")
                    }
                    .font(.system(size: FS.button, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 5)
                    .foregroundStyle(.white).background(l?.state == "发起中" ? Color(white: 0.25) : Color(red: 0.16, green: 0.62, blue: 0.38), in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).disabled(l?.state == "发起中")
                Text("给这条建 Build 任务，并让本机 Build 开始执行").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
            }
            Spacer(minLength: 0)
        }
    }

    func label(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(k).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.55))
            Text(v).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.8)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    func bullets(_ title: String, _ l: [String], _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(c)
            ForEach(Array(l.enumerated()), id: \.offset) { _, x in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("·").foregroundStyle(c)
                    Text(x).foregroundStyle(Color(white: 0.82)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }.font(.system(size: FS.small))
            }
        }
    }
}
