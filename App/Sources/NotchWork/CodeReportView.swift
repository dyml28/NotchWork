import SwiftUI

struct CodeReportView: View {
    @ObservedObject private var tasks = DailyTasks.shared
    @ObservedObject private var digest = DigestEngine.shared
    @ObservedObject var model = CodeReports.shared
    @State private var history: CodeReport?
    @State private var selected = ""
    @State private var query = ""
    @State private var today = true
    @State private var expanded = Set<String>()
    @State private var readError = false
    private let stages: [(String, String, String, Color)] = [
        ("dirty", "未提交", "doc.badge.ellipsis", .orange),
        ("ahead", "未推送", "arrow.up.circle", .blue),
        ("open", "待合入", "arrow.triangle.pull", UI.accent),
        ("merged", "当日合入", "checkmark.circle", .green)
    ]

    var body: some View {
        VStack(spacing: UI.gap) {
            HStack {
                Text("代码日报 · 功能进展").font(UI.title)
                Spacer()
                Menu(history?.date ?? model.latest?.date ?? "历史") {
                    ForEach(model.dates, id: \.self) { date in
                        Button(date) {
                            history = date == model.dates.first ? nil : try? model.load(date)
                            readError = history == nil && date != model.dates.first
                            expanded.removeAll()
                        }
                    }
                }.fixedSize()
                if model.running { ProgressView().controlSize(.small) }
                Button { Task { history = nil; readError = false; await model.refresh() } } label: {
                    Label(model.running ? "整理中" : "立即整理", systemImage: "arrow.clockwise")
                }.disabled(model.running || tasks.running || digest.running)
            }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.red) }
            if readError { Text("该日报无法读取").foregroundStyle(.orange) }
            if let report = history ?? model.latest {
                dashboard(report)
            } else {
                ContentUnavailableView(model.running ? "正在整理代码" : "暂无日报", systemImage: "chevron.left.forwardslash.chevron.right")
            }
        }.padding(UI.pad).frame(maxHeight: .infinity, alignment: .top)
    }

    private func dashboard(_ report: CodeReport) -> some View {
        let summary = report.features(today: today, query: query)
        let features = summary.items.filter { selected.isEmpty || $0.stages.contains(selected) }
        return VStack(spacing: UI.gap) {
            HStack {
                Text("\(report.updated.suffix(8)) 更新 · 每日 \(tasks.timeLabel) 开始")
                Spacer()
                if !report.warnings.isEmpty {
                    Menu("部分未覆盖") {
                        ForEach(report.warnings, id: \.self) { Text($0) }
                    }.fixedSize().foregroundStyle(.orange)
                }
            }.font(UI.meta).foregroundStyle(.secondary)
            if report.index == nil {
                ContentUnavailableView(model.running ? "正在归纳功能点" : "尚未归纳功能点", systemImage: "sparkles")
            } else {
                HStack(spacing: UI.row) {
                    ForEach(stages, id: \.0) { stage in
                        metric(stage, summary.items)
                    }
                }
                HStack {
                    TextField("搜索功能或产品", text: $query).textFieldStyle(.roundedBorder)
                    Picker("", selection: $today) {
                        Text("当日变动").tag(true)
                        Text("含历史积压").tag(false)
                    }.pickerStyle(.segmented).fixedSize()
                }
                HStack {
                    Text("\(features.count) 个功能点").font(UI.section)
                    if !selected.isEmpty { Button("清除筛选") { selected = "" }.buttonStyle(.link) }
                    Spacer()
                    Text("同一功能可能有多个状态").font(UI.meta).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(spacing: UI.row) {
                        ForEach(features) { item in feature(item) }
                        if features.isEmpty { Text("没有匹配的已识别功能").foregroundStyle(.secondary).padding() }
                    }
                }
                if !summary.uncertain.isEmpty {
                    let names = stages.filter { summary.uncertain.contains($0.0) }.map { $0.1 }
                    Text("\(names.joined(separator: "、"))有改动无法确定功能，未计入").font(UI.meta).foregroundStyle(.orange)
                }
                Text("AI 按产品功能归纳 · 未推送按本地远端引用估算 · 合入仅含我创建的 MR / PR")
                    .font(UI.meta).foregroundStyle(.secondary)
            }
        }
    }

    private func metric(_ s: (String, String, String, Color), _ items: [ProductFeature]) -> some View {
        let active = selected == s.0
        let count = items.filter { $0.stages.contains(s.0) }.count
        return Button { selected = active ? "" : s.0 } label: {
            VStack(alignment: .leading, spacing: UI.row) {
                Label(s.1, systemImage: s.2).font(UI.section).foregroundStyle(s.3)
                HStack(alignment: .firstTextBaseline) {
                    Text("\(count)").font(.system(size: cz(26), weight: .bold, design: .rounded))
                    Text("项功能").font(UI.meta).foregroundStyle(.secondary)
                }
                ProgressView(value: Double(count), total: Double(max(1, items.count))).tint(s.3)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(UI.gap)
                .background(s.3.opacity(active ? 0.19 : 0.08), in: RoundedRectangle(cornerRadius: UI.radius))
                .overlay(RoundedRectangle(cornerRadius: UI.radius).stroke(active ? s.3 : .clear))
        }.buttonStyle(.plain)
    }

    private func feature(_ item: ProductFeature) -> some View {
        let open = expanded.contains(item.title)
        return VStack(alignment: .leading, spacing: UI.row) {
            Button {
                if open { expanded.remove(item.title) } else { expanded.insert(item.title) }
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
        }.uiCard()
        .quoteMenu {
            let date = history?.date ?? model.latest?.date ?? ""
            let status = stages.filter { item.stages.contains($0.0) }.map { $0.1 }
            return ChatQuote(key: "feature:" + date + item.title, kind: "代码日报 " + date, title: item.title,
                             body: (item.projects + status + item.requests.map { $0.label + " " + $0.url }).joined(separator: " · "))
        }
    }
}
