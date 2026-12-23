import SwiftUI

struct CodeReportView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject private var tasks = DailyTasks.shared
    @ObservedObject private var digest = DigestEngine.shared
    @ObservedObject var model = CodeReports.shared
    @State private var history: CodeReport?
    @State private var selected = ""
    @State private var mode = ""
    @State private var query = ""
    @State private var today = true
    @State private var expanded = Set<String>()
    @State private var collapsed = Set<String>()
    @State private var readError = false
    private let stages: [(String, String, String, Color)] = [
        ("dirty", "未提交", "doc.badge.ellipsis", .orange),
        ("ahead", "未推送", "arrow.up.circle", .blue),
        ("open", "待合入", "arrow.triangle.pull", UI.accent),
        ("merged", "当日合入", "checkmark.circle", .green)
    ]

    var body: some View {
        VStack(spacing: UI.row) {
            HStack(spacing: UI.row) {
                Text(Page.code.rawValue).font(UI.title).fixedSize()
                if let report = history ?? model.latest {
                    Text("\(report.updated.suffix(8)) 更新").font(UI.meta).foregroundStyle(.secondary)
                        .lineLimit(1).help("每日 \(tasks.timeLabel) 开始整理")
                    if !report.warnings.isEmpty {
                        ZMenu("部分未覆盖", plain: true, font: UI.meta) {
                            report.warnings.map { ZMenuItem(title: $0, enabled: false) }
                        }.fixedSize().foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                ZMenu(history?.date ?? model.latest?.date ?? "历史") {
                    model.dates.map { date in
                        ZMenuItem(title: date, checked: date == (history?.date ?? model.latest?.date)) {
                            history = try? model.load(date)
                            mode = ""; selected = ""; query = ""
                            readError = history == nil
                            expanded.removeAll()
                        }
                    }
                }.fixedSize()
                if model.running { ProgressView().controlSize(UI.smallControl) }
                if history != nil {
                    Button("返回最新") { history = nil; mode = ""; selected = ""; query = "" }
                }
                Button { Task { expanded.removeAll(); readError = false; await model.refresh(history: history?.date) } } label: {
                    Label(model.running ? "整理中" : (history == nil ? "立即整理" : "补全归纳"), systemImage: "arrow.clockwise")
                }.disabled(model.running || tasks.running || digest.running)
            }.frame(height: cz(44))
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.red) }
            if readError { Text("该日报无法读取").foregroundStyle(.orange) }
            if let report = history ?? model.latest {
                dashboard(report)
                    .onChange(of: model.revision) {
                        if let day = history?.date { history = try? model.load(day) }
                    }
            } else {
                ClientEmptyState(icon: "chevron.left.forwardslash.chevron.right", title: model.running ? "正在整理代码" : "暂无日报")
            }
        }
        .onChange(of: (history ?? model.latest)?.date) { resetGroups() }
        .onChange(of: mode) { resetGroups() }
        .onChange(of: query) { collapsed.removeAll() }
        .onChange(of: selected) { collapsed.removeAll() }
        .onChange(of: today) { collapsed.removeAll() }
        .padding(.horizontal, UI.pad).frame(maxHeight: .infinity, alignment: .top)
    }

    private func dashboard(_ report: CodeReport) -> some View {
        let summary = report.projectFeatures(today: today, query: query, stage: selected)
        let features = summary.items.filter { selected.isEmpty || $0.stages.contains(selected) }
        return VStack(spacing: UI.row) {
            let complete = report.index?.complete == true
            let tab = mode.isEmpty ? (complete && (!query.isEmpty || !summary.items.isEmpty) ? "features" : "raw") : mode
            HStack {
                SegTabs(items: [("features", "功能点"), ("raw", "变动明细"),
                                ("commit", "本人提交 " + (report.commits.map { String($0.count) } ?? "—"))],
                        selection: Binding(get: { tab }, set: { mode = $0; query = "" }))
                Spacer()
                if !complete {
                    Text("已归纳 \(report.index?.labels.count ?? 0)/\(report.index?.hints.count ?? 0) 条线索，明细可查看")
                        .font(UI.meta).foregroundStyle(.orange)
                }
            }
            if tab != "features" {
                records(report, commits: tab == "commit")
            } else {
                HStack(spacing: UI.row) {
                    ForEach(stages, id: \.0) { stage in
                        metric(stage, summary.items)
                    }
                }
                HStack {
                    TextField("搜索项目或功能", text: $query).textFieldStyle(ZFieldStyle())
                    Text("\(summary.projects.count) 个项目 · \(features.count) 个功能点").font(UI.meta).foregroundStyle(.secondary).fixedSize()
                    if !selected.isEmpty { Button("清除筛选") { selected = "" }.buttonStyle(.link).fixedSize() }
                    SegTabs(items: [(true, "当日变动"), (false, "含历史积压")], selection: $today).fixedSize()
                }
                ScrollView {
                    LazyVStack(spacing: UI.row) {
                        ForEach(summary.projects) { group in
                            VStack(alignment: .leading, spacing: UI.row) {
                                projectHeader(group, unit: "个功能点")
                                if !collapsed.contains(group.id) {
                                    ForEach(group.items) { item in feature(item, repo: group.id) }
                                }
                            }
                        }
                        if features.isEmpty { Text("没有匹配的已识别功能").foregroundStyle(.secondary).padding() }
                        Text("跨项目功能在顶部去重统计 · 未推送按本地远端引用估算 · 合入仅含我创建的 MR / PR")
                            .font(UI.meta).foregroundStyle(.secondary).padding(.vertical, UI.row)
                    }.padding(.horizontal, 2)
                }.frame(maxHeight: .infinity)
                if !summary.uncertain.isEmpty {
                    let names = stages.filter { summary.uncertain.contains($0.0) }.map { $0.1 }
                    Text("\(names.joined(separator: "、"))有改动无法确定功能，未计入").font(UI.meta).foregroundStyle(.orange)
                }
            }
        }
    }

    private func records(_ report: CodeReport, commits: Bool) -> some View {
        let rows = (commits ? report.commits ?? [] : report.rows).filter {
            (commits || !today || $0.time.hasPrefix(report.date)) &&
            (query.isEmpty || ($0.repo + " " + $0.title + " " + $0.ref).localizedCaseInsensitiveContains(query))
        }
        let projects = ReportProject.grouped(rows, by: \.repo)
        return VStack(spacing: UI.row) {
            HStack {
                TextField("搜索项目、标题或编号", text: $query).textFieldStyle(ZFieldStyle())
                Text("\(projects.count) 个项目 · \(rows.count) 条").font(UI.meta)
                if !commits {
                    SegTabs(items: [(true, "当日变动"), (false, "含历史积压")], selection: $today)
                }
            }
            if commits {
                Text("按仓库配置邮箱和提交时间统计，含远端及备份引用，按哈希去重，排除合并提交。")
                    .font(UI.meta).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: UI.row) {
                    if rows.isEmpty {
                        Text(commits && report.commits == nil ? "该历史快照未采集提交明细" : "没有匹配的记录")
                    }
                    ForEach(projects) { group in
                        VStack(alignment: .leading, spacing: UI.row) {
                            projectHeader(group, unit: commits ? "次提交" : "条变动")
                            if !collapsed.contains(group.id) {
                                ForEach(group.items.indices, id: \.self) { i in
                                    record(group.items[i])
                                }
                            }
                        }
                    }
                }
            }.frame(maxHeight: .infinity)
        }
    }

    private func resetGroups() {
        collapsed.removeAll()
        expanded.removeAll()
    }

    private func projectHeader<Item>(_ group: ReportProject<Item>, unit: String) -> some View {
        let closed = collapsed.contains(group.id)
        return Button {
            if closed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
        } label: {
            HStack(spacing: cz(8)) {
                Image(systemName: closed ? "chevron.right" : "chevron.down")
                    .font(UI.caption).frame(width: cz(12))
                Image(systemName: "folder.fill").foregroundStyle(UI.accent)
                Text(verbatim: group.name).font(UI.section).lineLimit(1).layoutPriority(1)
                Text(verbatim: group.namespace).font(UI.meta).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text("\(group.items.count) \(unit)").font(UI.meta).monospacedDigit()
                    .foregroundStyle(.secondary).fixedSize()
            }.padding(.vertical, cz(6)).padding(.horizontal, cz(4)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(group.id)
    }

    private func record(_ row: CodeEntry) -> some View {
        let stage = stages.first { $0.0 == row.kind }?.1 ?? "提交"
        return VStack(alignment: .leading, spacing: cz(4)) {
            HStack {
                Text(stage).foregroundStyle(UI.accent)
                Text(String(row.ref.prefix(10)))
                Spacer()
                Text(row.time.replacingOccurrences(of: "T", with: " "))
            }.font(UI.meta).foregroundStyle(.secondary)
            Text(verbatim: row.title).font(UI.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.uiCard(padding: cz(9))
    }

    private func metric(_ s: (String, String, String, Color), _ items: [ProductFeature]) -> some View {
        let active = selected == s.0
        let count = items.filter { $0.stages.contains(s.0) }.count
        return Button { selected = active ? "" : s.0 } label: {
            HStack(spacing: cz(6)) {
                Image(systemName: s.2).foregroundStyle(s.3)
                Text(s.1).font(UI.callout).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(count)").font(UI.section).monospacedDigit().foregroundStyle(s.3)
            }
            .padding(.horizontal, cz(10)).frame(height: cz(34))
            .background(s.3.opacity(active ? 0.17 : 0.07), in: RoundedRectangle(cornerRadius: UI.chipRadius))
            .overlay(RoundedRectangle(cornerRadius: UI.chipRadius).stroke(active ? s.3 : .clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .quoteMenu {
            let date = history?.date ?? model.latest?.date ?? ""
            let names = items.filter { $0.stages.contains(s.0) }.map { $0.title }
            return ChatQuote(key: "metric:" + date + s.0, kind: "代码日报 " + date, title: s.1,
                             body: ChatQuote.clip(names.joined(separator: "\n"), 1500))
        }
    }

    private func feature(_ item: ProductFeature, repo: String) -> some View {
        let key = repo + "\n" + item.title
        let open = expanded.contains(key)
        return VStack(alignment: .leading, spacing: UI.row) {
            Button {
                if open { expanded.remove(key) } else { expanded.insert(key) }
            } label: {
                HStack {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(UI.caption).foregroundStyle(.secondary)
                    Text(item.title).font(UI.section).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    ForEach(stages, id: \.0) { stage in
                        if item.stages.contains(stage.0) {
                            Text(stage.1).font(UI.meta).foregroundStyle(stage.3).padding(.horizontal, cz(8))
                                .padding(.vertical, cz(4)).background(stage.3.opacity(0.1), in: Capsule()).fixedSize()
                        }
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                Text(item.projects.joined(separator: " · ")).font(UI.meta).foregroundStyle(.secondary)
                ForEach(item.requests, id: \.url) { request in
                    if let url = URL(string: request.url), url.scheme == "https" {
                        Link(destination: url) {
                            Text(verbatim: request.label + " ↗").font(UI.meta)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }.uiCard(padding: cz(9))
        .quoteMenu {
            let date = history?.date ?? model.latest?.date ?? ""
            let status = stages.filter { item.stages.contains($0.0) }.map { $0.1 }
            return ChatQuote(key: "feature:" + date + key, kind: "代码日报 " + date, title: item.title,
                             body: (item.projects + status + item.requests.map { $0.label + " " + $0.url }).joined(separator: " · "))
        }
    }
}
