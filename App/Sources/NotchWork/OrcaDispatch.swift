import AppKit
import Foundation

// MARK: - Orca 派给 worker 的会话：起个中文名字，找到派活的那个对话
// worker 收到的第一条消息是一大段英文说明，Kiro 自动起的标题也就是英文。
// 说明里写着任务号和派活对话的编号，拿它们去 Orca 自己的本地库里查中文任务名和父会话名（只读，绝不写）。

/// 从派工说明里读出来的东西
struct OrcaDispatch: Hashable, Sendable {
    var taskId: String
    var coordinator: String   // 派活对话的 Orca 编号（orca_session_id: 后面那串）
    var taskLine: String      // === TASK === 之后正文的第一行（已去掉「任务：」这类前缀），查不到任务名时用
}

/// 派活的父会话
struct OrcaParent: Hashable, Sendable {
    var chat: String          // Orca 会话编号
    var name: String          // 父会话名（主人当时的第一句话）
    var kiroSession: String   // 对应的 Kiro 会话编号，可能为空
}

enum OrcaLookup {
    /// 调试用：NOTCH_ORCA_HOME 指向别的目录时从那里读两个库（用来核对库不在、表不对时的退路）
    private static let orcaHome = ProcessInfo.processInfo.environment["NOTCH_ORCA_HOME"] ?? (NSHomeDirectory() + "/Library/Application Support/orca")
    static let orchDB = orcaHome + "/orchestration.db"
    static let sessDB = orcaHome + "/agent-session-domain.db"
    /// 查不到的过一分钟再查（任务可能刚建，库还没写进去）；查到的一直记着
    static let missRetry: TimeInterval = 60
    static let titleMax = 40

    private static let lock = NSLock()
    private static var titles: [String: (value: String?, at: Date)] = [:]
    private static var parents: [String: (value: OrcaParent?, at: Date)] = [:]

    // MARK: 解析派工说明

    /// 只认以派工说明开头的消息（前面最多有工具自动拼的 <session_context> 之类的块），主人贴来引用的不算
    static func isDispatch(_ raw: String) -> Bool {
        guard let r = raw.range(of: "You are working inside Orca"), raw.contains("Your task ID is:") else { return false }
        var head = String(raw[..<r.lowerBound])
        if head.count > 4000 { return false }
        for tag in ["session_context", "system-reminder"] {
            while let a = head.range(of: "<\(tag)>"), let b = head.range(of: "</\(tag)>", range: a.upperBound..<head.endIndex) {
                head.removeSubrange(a.lowerBound..<b.upperBound)
            }
        }
        return head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func parse(_ raw: String) -> OrcaDispatch? {
        guard isDispatch(raw), let tid = capture(raw, #"Your task ID is:\s*(task_[A-Za-z0-9_\-]+)"#) else { return nil }
        let coord = capture(raw, #"Your coordinator's Orca session ID is:\s*orca_session_id:([0-9A-Za-z\-]+)"#) ?? ""
        return OrcaDispatch(taskId: tid, coordinator: coord, taskLine: taskLine(raw))
    }

    private static func capture(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// === TASK === 之后第一行非空文字，去掉开头的「任务：」「主人要求：」「# 」这类前缀，截到合适长度
    static func taskLine(_ raw: String) -> String {
        guard let r = raw.range(of: "=== TASK ===") else { return "" }
        let body = raw[r.upperBound...]
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
            var t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("===") { continue }
            let prefixes = ["#", "任务：", "任务:", "主人要求：", "主人要求:", "需求：", "需求:", "目标：", "目标:", "Task:", "TASK:"]
            var changed = true
            while changed {
                changed = false
                for p in prefixes where t.hasPrefix(p) {
                    t = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces); changed = true
                }
            }
            if t.isEmpty || t.hasPrefix("You have new orchestration messages") { continue }
            return short(t, titleMax)
        }
        return ""
    }

    static func short(_ s: String, _ n: Int) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    // MARK: 查库（带缓存；库不在、表不对、查询失败都当查不到）

    /// 会话该显示的名字：中文任务名 → 任务正文第一行 → nil（调用方用原标题）
    static func title(for d: OrcaDispatch) -> String? {
        if let t = taskTitle(d.taskId), !t.isEmpty { return short(t, titleMax) }
        return d.taskLine.isEmpty ? nil : d.taskLine
    }

    static func taskTitle(_ id: String) -> String? {
        lock.lock()
        if let c = titles[id], c.value != nil || Date().timeIntervalSince(c.at) < missRetry { lock.unlock(); return c.value }
        lock.unlock()
        var v: String? = nil
        if FileManager.default.fileExists(atPath: orchDB), let db = SQLiteRO(orchDB),
           let row = db.query("SELECT task_title, display_name FROM tasks WHERE id = ?1 LIMIT 1", [.text(id)]).first {
            let a = (row.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let b = (row.count > 1 ? row[1].text ?? "" : "").trimmingCharacters(in: .whitespacesAndNewlines)
            v = !a.isEmpty ? a : (!b.isEmpty ? b : nil)
        }
        lock.lock(); titles[id] = (v, Date()); lock.unlock()
        return v
    }

    static func parent(_ coord: String) -> OrcaParent? {
        if coord.isEmpty { return nil }
        lock.lock()
        if let c = parents[coord], c.value != nil || Date().timeIntervalSince(c.at) < missRetry { lock.unlock(); return c.value }
        lock.unlock()
        var v: OrcaParent? = nil
        if FileManager.default.fileExists(atPath: sessDB), let db = SQLiteRO(sessDB),
           let row = db.query("SELECT record_json FROM agent_session_records WHERE session_id = ?1 LIMIT 1", [.text(coord)]).first,
           let s = row.first?.text, let d = s.data(using: .utf8),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            var name = ((j["conversationName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 父会话自己也是被派出去的 worker 时，名字会是那段英文说明：改用 Kiro 起的标题
            if name.isEmpty || name.hasPrefix("You are working inside Orca") || name.hasPrefix("<session_context") {
                name = (((j["providerConversationTitle"] as? [String: Any])?["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // bot 的主聊天在 Orca 里就叫「Home」：写成「某某 的主对话」更好认
            if name == "Home" {
                let bot = ((j["launchDirectory"] as? String) ?? "").split(separator: "/").last.map(String.init) ?? ""
                name = bot.isEmpty ? "主对话（Home）" : bot + " 的主对话"
            }
            let chain = j["providerHandleChain"] as? [[String: Any]] ?? []
            let h = chain.last?["handle"] as? [String: Any]
            let native = (h?["nativeId"] as? String) ?? (h?["sessionId"] as? String) ?? ""
            if !name.isEmpty { v = OrcaParent(chat: coord, name: name, kiroSession: native) }
        }
        lock.lock(); parents[coord] = (v, Date()); lock.unlock()
        return v
    }

    // MARK: 跳到父会话：沿用「AI 待办」里在 Orca 打开的做法

    /// 成功返回给主人看的一句提示（可能为空）；失败抛错
    static func openChat(_ chat: String, name: String) async throws -> String {
        let r = try CLI.result(try await CLI.run(OrcaSource.exe, ["agent", "show", "orca_session_id:" + chat, "--json"]))
        let place = (r["places"] as? [[String: Any]])?.first
        let w = (place?["worktreeId"] as? String) ?? ""
        let ws = (place?["workspace"] as? String) ?? ""
        if !w.isEmpty, !w.hasPrefix("folder:") {
            _ = try CLI.result(try await CLI.run(OrcaSource.exe, ["worktree", "activate", "--worktree", w, "--json"]))
            return ""
        }
        // bot 的聊天在文件夹工作区里，Orca 的命令行还不能直接打开：把 Orca 叫到前面，告诉主人去哪找
        await MainActor.run {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Orca.app"), configuration: .init())
        }
        return ws.isEmpty ? "已切到 Orca，在左侧找「\(short(name, 16))」这个对话" : "已切到 Orca，在左侧「\(ws)」里找「\(short(name, 16))」这个对话"
    }
}
