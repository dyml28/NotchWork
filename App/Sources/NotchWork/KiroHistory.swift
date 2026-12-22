import Foundation

struct HistorySession: Identifiable {
    let sid: String
    var id: String { source == "Kiro" ? sid : source + "::" + sid }
    let title: String
    let cwd: String
    let updated: Date
    var source = "Kiro"
    var path = ""
    var nativeID = ""
    var label: String { source == "灵基" ? "灵基 Build" : source }
}

enum KiroHistory {
    static func valid(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 160 && id.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        }
    }

    // 只读元数据，选中会话后才读取消息。
    static func list(root: String = ConvReplyRouter.kiroHome + "/sessions") -> [HistorySession] {
        let fm = FileManager.default
        var rows: [String: HistorySession] = [:]
        func add(_ id: String, _ path: String) {
            guard valid(id), let data = fm.contents(atPath: path),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let cwd = (meta["workspacePaths"] as? [String])?.first ?? meta["cwd"] as? String ?? ""
            let date = RunningReader.isoDate((meta["lastModifiedAt"] ?? meta["updated_at"]) as? String)
                ?? (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            let title = KiroTranscript.strip(meta["title"] as? String ?? "")
            rows[id] = HistorySession(sid: id, title: title.isEmpty ? id : String(title.prefix(160)), cwd: cwd, updated: date)
        }
        for group in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            if Task.isCancelled { return [] }
            let dir = root + "/" + group
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if group == "cli", name.hasSuffix(".json") {
                    add(String(name.dropLast(5)), dir + "/" + name)
                } else if name.hasPrefix("sess_") {
                    add(name, dir + "/" + name + "/session.json")
                }
            }
        }
        return rows.values.sorted { $0.updated > $1.updated }
    }

    static func messages(_ id: String) -> [ChatMsg] {
        guard valid(id) else { return [] }
        if !id.hasPrefix("sess_") { return KiroTranscript.load(id) }
        guard let dir = ConvReplyRouter.sessionDir(id),
              let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/messages.jsonl"), options: .mappedIfSafe) else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [ChatMsg] {
        var messages: [ChatMsg] = []
        for (i, line) in data.split(separator: 10).enumerated() {
            guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = row["payload"] as? [String: Any],
                  let role = payload["type"] as? String, role == "user" || role == "assistant",
                  let raw = payload["content"] as? String else { continue }
            let text = role == "user" ? KiroTranscript.strip(cleanUserText(raw)) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                messages.append(ChatMsg(id: "v3-\(i)", role: role, text: text, at: RunningReader.isoDate(row["timestamp"] as? String)))
            }
        }
        return messages
    }
}
