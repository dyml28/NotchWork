import SwiftUI
import SQLite3

struct RuntimeUsage: Equatable, Sendable {
    let summary: String
    let detail: String
    var ratio: Double? = nil
    var over: Bool { (ratio ?? 0) > 1 }

    static func kiro(_ text: String) -> Self? {
        let clean = AI.clean(text)
        guard let match = clean.firstMatch(of: #/Credits\s*\(([\d,.]+)\s+of\s+([\d,.]+)[^)]*\)/#),
              let used = Double(match.1.replacingOccurrences(of: ",", with: "")),
              let limit = Double(match.2.replacingOccurrences(of: ",", with: "")),
              used.isFinite, used >= 0, limit.isFinite, limit > 0 else { return nil }
        var detail = "预计已用 \(used.formatted()) / \(limit.formatted()) 积分"
        if used > limit { detail += "，超出 \((used-limit).formatted(.number.precision(.fractionLength(0...2))))" }
        if let reset = clean.firstMatch(of: #/resets on (\d{4}-\d{2}-\d{2})/#) {
            detail += "\n\(reset.1) 重置"
        }
        return Self(summary: String(format: "已用 %.1f%%", used / limit * 100), detail: detail, ratio: used / limit)
    }

    static func readKiro(_ exe: String) async -> Self? {
        let result = await ActionProc.run(exe, ["--v2", "chat", "--no-interactive", "/usage"],
            cwd: NSTemporaryDirectory(), env: ActionProc.env(forExe: exe), timeout: 15)
        guard result.code == 0, !result.timedOut else { return nil }
        return kiro(String(decoding: result.out + result.err, as: UTF8.self))
    }

    // 只取本月助手消息的计费字段，不读取消息正文。时间戳为毫秒。
    static func lingee(path: String, now: Date = Date()) -> Self? {
        guard let month = Calendar.current.dateInterval(of: .month, for: now) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        let sql = """
        SELECT sum(tokens), count(*) FROM (
          SELECT CASE WHEN json_valid(CAST(meta AS TEXT))
            THEN json_extract(CAST(meta AS TEXT), '$.message.usage.billing_tokens') END AS tokens
          FROM local_message WHERE role='assistant' AND time_created >= ? AND time_created < ?
        )
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt, 1, Int64(month.start.timeIntervalSince1970 * 1000))
        sqlite3_bind_int64(stmt, 2, Int64(month.end.timeIntervalSince1970 * 1000))
        guard sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) == SQLITE_INTEGER || sqlite3_column_int64(stmt, 1) == 0 else { return nil }
        let n = sqlite3_column_int64(stmt, 0)
        let short = n >= 10000 ? String(format: "%.1f万", Double(n)/10000) : String(n)
        return Self(summary: "本月 \(short) Token", detail: "本月本机记录的计费 Token 合计 \(n.formatted())\n仅统计灵基 CLI 本地库，账号总额度未知")
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published private(set) var enabled: [AIRuntime] = []
    @Published private(set) var values: [AIRuntime: RuntimeUsage] = [:]
    @Published private(set) var loading = Set<AIRuntime>()
    private var last: [AIRuntime: Date] = [:]

    func refresh() {
        let tools: [AIRuntime] = [.kiro, .lingee]
        enabled = tools.filter { $0.resolve()?.fallback == false }
        for rt in tools {
            guard let tool = rt.resolve(), !tool.fallback else {
                values[rt] = nil
                last[rt] = nil
                continue
            }
            guard !loading.contains(rt) else { continue }
            if let date = last[rt], Date().timeIntervalSince(date) < (values[rt] == nil ? 30 : 300),
               Calendar.current.isDateInToday(date) { continue }
            loading.insert(rt)
            Task {
                defer { loading.remove(rt) }
                let value: RuntimeUsage?
                if rt == .kiro {
                    value = await RuntimeUsage.readKiro(tool.exe)
                } else {
                    value = await Task.detached(priority: .utility) {
                        let root = ProcessInfo.processInfo.environment["LINGEE_HOME"] ?? NSHomeDirectory() + "/.lingee"
                        return RuntimeUsage.lingee(path: root + "/data/localharness.db")
                    }.value
                }
                guard rt.resolve()?.exe == tool.exe else {
                    enabled.removeAll { $0 == rt }
                    values[rt] = nil
                    last[rt] = nil
                    return
                }
                values[rt] = value
                last[rt] = Date()
            }
        }
    }
}

struct UsageBar: View {
    let open: Bool
    @StateObject private var usage = UsageStore()
    @State private var hovered: AIRuntime?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(usage.enabled) { rt in
                let value = usage.values[rt]
                let status = usage.loading.contains(rt) ? "查询中…" : "暂时无法获取用量"
                UsageRing(runtime: rt, value: value, highlighted: hovered == rt)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { hovered = rt }
                        else if hovered == rt { hovered = nil }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(rt.label)
                    .accessibilityValue(value.map { $0.summary + "，" + $0.detail } ?? status)
            }
        }
        .overlay(alignment: .topLeading) {
            if let rt = hovered, usage.enabled.contains(rt) {
                let value = usage.values[rt]
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text(rt.label).bold()
                        if let value {
                            Text(value.summary).monospacedDigit()
                                .foregroundStyle(value.over ? Color.orange : Color.white)
                        }
                    }
                    Text(value?.detail ?? (usage.loading.contains(rt) ? "查询中…" : "暂时无法获取用量"))
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.78))
                        .lineSpacing(3)
                }
                .font(.system(size: 13)).fixedSize()
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.14)) }
                .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                .offset(x: rt == usage.enabled.first ? 0 : 38, y: 36)
                .allowsHitTesting(false)
            }
        }
        .task(id: open) {
            guard open else { hovered = nil; return }
            while !Task.isCancelled {
                usage.refresh()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }
}

private struct UsageRing: View {
    let runtime: AIRuntime
    let value: RuntimeUsage?
    let highlighted: Bool

    // 用本机应用图标。只装了 CLI 的机器显示首字。
    private static let icons: [AIRuntime: NSImage] = {
        var result: [AIRuntime: NSImage] = [:]
        for (runtime, name) in [(AIRuntime.kiro, "Kiro"), (.lingee, "金蝶灵基")] {
            let path = AIRuntime.appsRoot + "/" + name + ".app"
            if FileManager.default.fileExists(atPath: path) {
                result[runtime] = NSWorkspace.shared.icon(forFile: path)
            }
        }
        return result
    }()

    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(highlighted ? 0.16 : 0.05))
            Circle().strokeBorder(.white.opacity(0.12), lineWidth: 2)
            if let ratio = value?.ratio {
                Circle().inset(by: 1).trim(from: 0, to: min(1, ratio))
                    .stroke(value?.over == true ? Color.orange : Color.purple,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                // 灵基没有套餐上限，用虚线环区分，避免虚构进度。
                Circle().strokeBorder(value == nil ? Color.gray : Color.cyan,
                    style: StrokeStyle(lineWidth: 2, dash: [3.5, 2]))
            }
            if let icon = Self.icons[runtime] {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            } else {
                Text(runtime == .kiro ? "K" : "灵").font(.system(size: 13, weight: .bold))
            }
        }
        .frame(width: 30, height: 30)
        .scaleEffect(highlighted ? 1.08 : 1)
        .animation(.easeOut(duration: 0.12), value: highlighted)
    }
}
