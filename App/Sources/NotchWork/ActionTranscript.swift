import Foundation

// MARK: - 从 Kiro 自己的记录里读出一次对话的全部来回
// 位置：~/.kiro/sessions/cli/<对话编号>.jsonl（旧引擎 v2，一行一条消息）
// 每行：{"kind":"Prompt|AssistantMessage|ToolResults","data":{"content":[{"kind":"text|thinking|toolUse|toolResult","data":…}]}}
// Prompt = 我发的话；AssistantMessage 里有 AI 的文字和它调用的工具（toolUse）；ToolResults 是工具的返回。

struct ChatStep: Identifiable, Hashable {
    var id: String
    var name: String      // shell / read / write / grep …
    var detail: String    // 命令或路径
    var result: String    // 工具返回（已截短）
    var failed: Bool
}

struct ChatMsg: Identifiable, Hashable {
    var id: String
    var role: String      // user / assistant
    var text: String
    var steps: [ChatStep] = []
    var at: Date? = nil
}

enum ActionTranscript {
    static func file(_ sid: String) -> String {
        (NSHomeDirectory() as NSString).appendingPathComponent(".kiro/sessions/cli/\(sid).jsonl")
    }

    /// 读不到（文件没有、一条都解析不出）返回 nil，由调用方用应用自己存的内容兜底
    static func load(_ sid: String) -> [ChatMsg]? {
        guard let d = FileManager.default.contents(atPath: file(sid)) else { return nil }
        var out: [ChatMsg] = []
        var stepAt: [String: (Int, Int)] = [:]
        for (n, line) in String(decoding: d, as: UTF8.self).split(separator: "\n").enumerated() {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let kind = o["kind"] as? String, let data = o["data"] as? [String: Any],
                  let content = data["content"] as? [[String: Any]] else { continue }
            let mid = (data["message_id"] as? String) ?? "l\(n)"
            var at: Date? = nil
            if let m = data["meta"] as? [String: Any], let ts = m["timestamp"] as? Double { at = Date(timeIntervalSince1970: ts) }
            switch kind {
            case "Prompt":
                let t = content.compactMap { ($0["kind"] as? String) == "text" ? $0["data"] as? String : nil }.joined(separator: "\n")
                let shown = strip(t)
                if !shown.isEmpty { out.append(ChatMsg(id: mid, role: "user", text: shown, at: at)) }
            case "AssistantMessage":
                var text = "", steps: [ChatStep] = []
                for c in content {
                    switch c["kind"] as? String {
                    case "text": text += (c["data"] as? String) ?? ""
                    case "toolUse":
                        if let t = c["data"] as? [String: Any] {
                            let tid = (t["toolUseId"] as? String) ?? UUID().uuidString
                            steps.append(ChatStep(id: tid, name: (t["name"] as? String) ?? "工具", detail: describe(t["input"]), result: "", failed: false))
                        }
                    default: break
                    }
                }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty && steps.isEmpty { continue }
                for (j, s) in steps.enumerated() { stepAt[s.id] = (out.count, j) }
                out.append(ChatMsg(id: mid, role: "assistant", text: text, steps: steps, at: at))
            case "ToolResults":
                for c in content where (c["kind"] as? String) == "toolResult" {
                    guard let t = c["data"] as? [String: Any], let tid = t["toolUseId"] as? String, let pos = stepAt[tid] else { continue }
                    let txt = ((t["content"] as? [[String: Any]]) ?? []).compactMap { $0["data"] as? String }.joined(separator: "\n")
                    out[pos.0].steps[pos.1].result = String(txt.prefix(1200))
                    out[pos.0].steps[pos.1].failed = (t["status"] as? String) == "error"
                }
            default: break
            }
        }
        return out.isEmpty ? nil : out
    }

    /// 去掉应用自己加在前面的后台说明，显示主人看得懂的原话
    static func strip(_ t: String) -> String {
        var s = t
        for w in ["【桌宠后台一键动作】", "【桌宠追问】"] where s.hasPrefix(w) {
            if let r = s.range(of: "\n\n") { s = String(s[r.upperBound...]) } else { s = "" }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把工具入参变成一句人话：命令、路径之类
    static func describe(_ input: Any?) -> String {
        guard let i = input as? [String: Any] else { return "" }
        if let c = i["command"] as? String { return c }
        if let ops = i["operations"] as? [[String: Any]] {
            return ops.map { ($0["path"] as? String ?? "") + (($0["mode"] as? String).map { "（\($0)）" } ?? "") }.joined(separator: "，")
        }
        if let p = i["path"] as? String { return p }
        if let q = i["pattern"] as? String { return q }
        if let d = try? JSONSerialization.data(withJSONObject: i), let s = String(data: d, encoding: .utf8) { return String(s.prefix(200)) }
        return ""
    }

    /// 兜底：用应用自己存的对话
    static func fallback(_ r: ActionRun) -> [ChatMsg] {
        (r.turns ?? []).enumerated().map { ChatMsg(id: "t\($0.offset)", role: $0.element.role, text: $0.element.role == "user" ? strip($0.element.text) : $0.element.text, at: $0.element.at) }
    }
}
