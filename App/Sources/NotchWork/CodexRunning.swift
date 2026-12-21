import Combine
import Foundation

/// Only the tail badge consumes this count. Never open Codex transcripts.
enum CodexRunning {
    private struct Lease: Decodable { let expires: TimeInterval }
    static let state = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/NotchWork/codex-running.json")

    static func count(at url: URL, now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        guard let data = try? Data(contentsOf: url),
              let leases = try? JSONDecoder().decode([String: Lease].self, from: data)
        else { return 0 }
        return leases.values.filter { $0.expires > now }.count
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
