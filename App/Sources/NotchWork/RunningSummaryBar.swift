import SwiftUI

struct RunningSummaryBar: View {
    @ObservedObject private var run = RunningStore.shared
    @ObservedObject private var assistant = AssistantStore.shared

    var body: some View {
        var rows = run.items.map { item in
            let title = item.title == "（没有标题）" ? "" : item.title
            let candidates = item.taskId.isEmpty ? [item.excerpt, title] : [title, item.excerpt]
            return SummaryRow(id: item.id, tool: item.tool, candidates: candidates + [item.project])
        }
        for id in run.codexTitles.keys.sorted() {
            rows.append(SummaryRow(id: "codex:" + id, tool: "Codex", candidates: [run.codexTitles[id] ?? ""]))
        }
        if assistant.busy {
            let request = assistant.messages.last { $0.role == .user }
            rows.insert(SummaryRow(id: "assistant", tool: "助手", candidates: [request?.text ?? "", assistant.phase]), at: 0)
        }
        return SummaryCarousel(rows: rows)
    }
}

struct SummaryRow: Identifiable {
    let id: String
    let tool: String
    let text: String

    init(id: String, tool: String, candidates: [String]) {
        self.id = id
        self.tool = tool
        let lines = candidates.map { $0.prefix(160).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        text = lines.first { $0.count >= 5 } ?? lines.first { !$0.isEmpty } ?? "对话进行中"
    }
}

struct SummaryCarousel: View {
    let rows: [SummaryRow]
    @State private var selected: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RotationKey: Equatable {
        let ids: [String]
        let selected: String?
    }

    private func advance() {
        guard rows.count > 1 else { return }
        let current = rows.firstIndex { $0.id == selected } ?? 0
        withAnimation(.easeInOut(duration: 0.3)) {
            selected = rows[(current + 1) % rows.count].id
        }
    }

    var body: some View {
        let index = rows.firstIndex { $0.id == selected } ?? 0
        return ZStack {
            if !rows.isEmpty {
                let row = rows[index]
                HStack(spacing: 7) {
                    Circle().fill(Color.mint).frame(width: 6, height: 6)
                    Text(row.tool).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.mint).fixedSize()
                    Text(row.text).font(.system(size: 13)).foregroundStyle(Color(white: 0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if rows.count > 1 {
                        Text("\(index + 1)/\(rows.count)").font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
                .lineLimit(1)
                .frame(height: 30)
                .help(rows.count > 1 ? "\(row.text)\n点击切换到下一条" : row.text)
                .id(row.id)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { advance() }
        // 手动切换后重新计时，让新任务完整展示 3 秒。
        .task(id: RotationKey(ids: rows.map(\.id), selected: selected)) {
            let visible = rows.first { $0.id == selected }?.id ?? rows.first?.id
            if selected != visible {
                selected = visible
                return
            }
            guard rows.count > 1 else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            advance()
        }
    }
}
