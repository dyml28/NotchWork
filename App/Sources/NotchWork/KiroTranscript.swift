import Foundation

struct ChatMsg: Identifiable, Hashable {
    var id: String
    var role: String
    var text: String
    var at: Date? = nil
}

// 「对话」页使用的本地 Kiro v2 记录，只展示用户和助手的文字。
enum KiroTranscript {
    static func load(_ sid: String) -> [ChatMsg] {
        guard KiroHistory.valid(sid),
              let data = FileManager.default.contents(atPath: ConvReplyRouter.kiroHome + "/sessions/cli/" + sid + ".jsonl") else { return [] }
        return parse(data)
    }

    static func parse(_ data: Data) -> [ChatMsg] {
        data.split(separator: 10).enumerated().compactMap { i, line in
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let kind = record["kind"] as? String, kind == "Prompt" || kind == "AssistantMessage",
                  let body = record["data"] as? [String: Any],
                  let blocks = body["content"] as? [[String: Any]] else { return nil }
            let mine = kind == "Prompt"
            let raw = blocks.compactMap { $0["kind"] as? String == "text" ? $0["data"] as? String : nil }
                .joined(separator: mine ? "\n" : "")
            let text = mine ? strip(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let timestamp = (body["meta"] as? [String: Any])?["timestamp"] as? Double
            return ChatMsg(id: "v2-\(i)", role: mine ? "user" : "assistant", text: text,
                           at: timestamp.map { Date(timeIntervalSince1970: $0) })
        }
    }

    /// 去掉应用自己加在前面的后台说明，显示主人看得懂的原话
    static func strip(_ t: String) -> String {
        var s = t
        if s.hasPrefix(ConvReplyRouter.wrapper) { s.removeFirst(ConvReplyRouter.wrapper.count) }
        for w in ["【桌宠后台一键动作】", "【桌宠追问】"] where s.hasPrefix(w) {
            if let r = s.range(of: "\n\n") { s = String(s[r.upperBound...]) } else { s = "" }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
