import Combine
import Foundation

/// Use active hook IDs and local thread titles only. Never open Codex transcripts.
enum CodexRunning {
    private struct Lease: Decodable { let expires: TimeInterval }
    static let state = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/NotchWork/codex-running.json")

    static func count(at url: URL, now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        activeIDs(at: url, now: now).count
    }

    private static func activeIDs(at url: URL, now: TimeInterval) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let leases = try? JSONDecoder().decode([String: Lease].self, from: data)
        else { return [] }
        return leases.compactMap { $0.value.expires > now ? $0.key : nil }.sorted()
    }

    static func titles() -> [String: String] {
        let ids = activeIDs(at: state, now: Date().timeIntervalSince1970)
        guard !ids.isEmpty else { return [:] }
        var result = Dictionary(uniqueKeysWithValues: ids.map { ($0, "对话进行中") })
        let index = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/session_index.jsonl")
        struct Entry: Decodable { let id: String, thread_name: String }
        if let data = try? Data(contentsOf: index) {
            let decoder = JSONDecoder()
            for line in data.split(separator: 10) {
                if let entry = try? decoder.decode(Entry.self, from: line), result[entry.id] != nil,
                   !entry.thread_name.isEmpty { result[entry.id] = entry.thread_name }
            }
        }
        return result
    }

    // Read only the small hook snapshot, independently of the 5/30 s session scan.
    static func counts(at url: URL = state) -> AnyPublisher<Int, Never> {
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .prepend(Date())
            .receive(on: DispatchQueue(label: "NotchWork.codexBadge", qos: .utility))
            .map { _ in count(at: url) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
