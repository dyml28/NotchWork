import SwiftUI

struct CodeEntry: Codable {
    let kind, repo, title, ref, branch, time: String
    let path, url, targetBranch: String?
    var project: String { String(repo.split(separator: "/").last ?? "") }

}

struct CodeReport: Codable {
    let date, updated: String
    let repositories, trees: Int
    let warnings: [String]
    let rows: [CodeEntry]
    var index: FeatureIndex?
}

@MainActor
final class CodeReports: ObservableObject {
    static let shared = CodeReports()
    private let folder = URL(fileURLWithPath: Paths.home).appendingPathComponent("code-reports")
    @Published var latest: CodeReport?
    @Published var dates: [String] = []
    @Published var running = false
    @Published var error = ""

    func load(_ day: String) throws -> CodeReport {
        guard dates.contains(day) else { throw HubError(message: "这天还没有代码日报") }
        var report = try JSONDecoder().decode(CodeReport.self, from: Data(contentsOf: folder.appendingPathComponent(day + ".json")))
        if let data = try? Data(contentsOf: folder.appendingPathComponent(day + ".features.json")),
           let index = try? JSONDecoder().decode(FeatureIndex.self, from: data),
           index.hints == report.sources.map(\.hint) { report.index = index }
        return report
    }

    private func reload() {
        dates = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil }
            .map { String($0.dropLast(5)) }.sorted(by: >)
        latest = try? load(dates.first ?? "")
    }

    func start() { reload() }

    func refresh() async {
        guard !running else { return }
        running = true
        defer { running = false }
        error = ""
        let success = await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = [Paths.home + "/bin/code_report.py"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            p.environment = env
            do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 }
            catch { return false }
        }.value
        if success {
            let previous = latest?.index
            reload()
            if var report = latest, report.index == nil {
                if let index = await FeatureJudge.classify(report.sources.map(\.hint), previous: previous) {
                    report.index = index
                    do {
                        try JSONEncoder().encode(index).write(to: folder.appendingPathComponent(report.date + ".features.json"), options: .atomic)
                        latest = report
                    } catch { self.error = "功能归纳保存失败" }
                } else { error = "功能归纳未完成，请检查助手 AI 后重新整理" }
            }
        }
        if !success || latest == nil { error = "整理失败，请检查采集脚本和扫描目录配置" }
    }

    func command(_ cmd: String, _ args: [String: Any]) async throws -> Any {
        if cmd == "dates" { reload(); return dates }
        if cmd == "sync" {
            if DailyTasks.shared.running {
                while DailyTasks.shared.running { try await Task.sleep(nanoseconds: 250_000_000) }
            } else if DigestEngine.shared.running {
                throw HubError(message: "事项小结正在整理，请稍后刷新")
            } else if running {
                while running { try await Task.sleep(nanoseconds: 250_000_000) }
            } else { await refresh() }
            if !error.isEmpty { throw HubError(message: error) }
        } else if cmd != "list" { throw HubError(message: "可用命令为 list、dates、sync") }
        if dates.isEmpty { reload() }
        let report = try load(args["date"] as? String ?? dates.first ?? "")
        let kind = args["kind"] as? String
        let q = args["q"] as? String ?? ""
        guard report.index != nil else { throw HubError(message: "尚未按功能归纳，请运行 code sync") }
        let summary = report.features(today: args["today"] != nil, query: q)
        let rows = kind.map { stage in summary.items.filter { $0.stages.contains(stage) } } ?? summary.items
        let limit = min(100, max(1, Int(args["limit"] as? String ?? "") ?? 20))
        let offset = max(0, Int(args["offset"] as? String ?? "") ?? 0)
        let data = try JSONEncoder().encode(Array(rows.dropFirst(offset).prefix(limit)))
        return ["updated": report.updated, "warnings": report.warnings, "running": running,
                "uncertainStages": summary.uncertain, "unit": "功能点",
                "counts": Dictionary(grouping: rows.flatMap(\.stages), by: { $0 }).mapValues(\.count),
                "total": rows.count, "rows": try JSONSerialization.jsonObject(with: data)] as [String: Any]
    }
}
