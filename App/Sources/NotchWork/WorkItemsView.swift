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

// MARK: - 「工作项」页签：上面「同步」和筛选标签，下面先是待测（从对话页签挪过来），再按进度分组（要关注的在前），点一行就地展开详情

struct WorkItemsTab: View {
    @ObservedObject var store: WorkItemStore
    @ObservedObject private var pending = PendingStore.shared
    /// 待测这一段收没收起，记住上次的选择
    @AppStorage("pendingFolded") private var pendingFolded = false
    /// 一键执行阈值：设置里改了，这里马上跟着变
    @AppStorage(WorkItemJudge.thresholdKey) private var threshold = 80
    @State private var filter: WorkItemFilter
    @State private var open: String?

    init(store: WorkItemStore) {
        self.store = store
        _filter = State(initialValue: store.demoFilter ?? .all)
        _open = State(initialValue: store.demoOpen)
    }

    var body: some View {
        let t = WorkItemJudge.testThreshold ?? min(100, max(0, threshold))
        let shown = store.items.filter { filter.match($0, t) }
        VStack(alignment: .leading, spacing: 8) {
            header
            if !store.items.isEmpty { chips(t) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !pending.items.isEmpty { pendingSection }
                    if store.result == nil {
                        if !store.syncing {
                            Text("还没同步过。点「同步」查一次 Linky 里你处理的和你提的工作项，工作项 bot 会判断每条做到哪了，并给没做完的打信心分（AI 能不能直接做完）。")
                                .font(.system(size: FS.body)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else if store.items.isEmpty {
                        Text("没有要跟的工作项（已结束的不列）").font(.system(size: FS.body)).foregroundStyle(.secondary)
                    } else if shown.isEmpty {
                        Text("「\(filter.rawValue)」下没有工作项").font(.system(size: FS.body)).foregroundStyle(.secondary)
                    }
                    ForEach(WorkItemJudge.order, id: \.self) { v in
                        let l = shown.filter { $0.verdict == v }
                        if !l.isEmpty {
                            Text("\(v) \(l.count)").font(.system(size: FS.title, weight: .semibold)).padding(.top, 4)
                            ForEach(l) { it in
                                WorkItemRow(item: it, threshold: t, expanded: open == it.code, store: store) {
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

    /// 待测：改完等主人测的需求和缺陷（来自待测试清单和阶段是待测试的对话）
    @ViewBuilder var pendingSection: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { pendingFolded.toggle() } } label: {
            HStack(spacing: 6) {
                Text((pendingFolded ? "▸ " : "▾ ") + "待测 \(pending.items.count)").font(.system(size: FS.title, weight: .semibold))
                if pending.overdue > 0 { Text("\(pending.overdue) 件超过 3 天").font(.system(size: FS.small)).foregroundStyle(warnRed) }
                Spacer()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top, 4)
        if !pendingFolded { ForEach(pending.items) { it in PendingRow(it: it) } }
    }

    func chips(_ t: Int) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WorkItemFilter.allCases, id: \.self) { f in
                    let n = store.items.filter { f.match($0, t) }.count
                    let on = filter == f
                    Button { filter = f } label: {
                        Text("\(f.rawValue) \(n)").font(.system(size: FS.small, weight: on ? .semibold : .regular))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .foregroundStyle(on ? Color.black : Color(white: 0.75))
                            .background(on ? Color.white : Color(white: 0.14), in: Capsule())
                    }.buttonStyle(.plain).fixedSize()
                }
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
        var s = "上次同步 \(f.string(from: r.syncedAt)) · \(r.items.count) 条" + (ex > 0 ? "（已结束的 \(ex) 条没列）" : "")
        if let n = r.judgedNow { s += n > 0 ? " · 这次 AI 判断了 \(n) 条" : " · 都没变化，沿用上次的判断" }
        return s
    }
}

struct WorkItemRow: View {
    var item: WorkItem
    var threshold: Int
    var expanded: Bool
    @ObservedObject var store: WorkItemStore
    var toggle: () -> Void
    @State private var hover = false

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

    /// 一行：标题、进度、分数，下面一句话结论
    var head: some View {
        let vc = verdictColors(item.verdict)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title).font(.system(size: FS.body, weight: .medium)).lineLimit(expanded ? 3 : 1)
                Spacer(minLength: 6)
                Badge(text: item.verdict, fg: vc.fg, bg: vc.bg, fs: FS.small)
                scoreBadge
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(white: 0.45))
            }
            Text(line).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.7)).lineLimit(expanded ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
            if let l = item.launch { launchLine(l) }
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
                Text(([item.typeName, item.status] + (item.mine ? ["我处理"] : []) + (item.created ? ["我提的"] : [])).filter { !$0.isEmpty }.joined(separator: " · "))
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
