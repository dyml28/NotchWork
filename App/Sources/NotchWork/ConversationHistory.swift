import Foundation

enum ConversationHistory {
    static let harness = NSHomeDirectory() + "/.lingee/data/localharness.db"

    static func list() -> [HistorySession] {
        var rows: [HistorySession] = []
        var native = Set<String>()
        if let db = SQLiteRO(ConvReplyRouter.orcaDB) {
            let sql = """
                SELECT r.session_id, json_extract(record_json,'$.conversationName'),
                json_extract(record_json,'$.providerConversationTitle.title'),
                json_extract(record_json,'$.launchDirectory'), s.last_activity_at,
                json_extract(record_json,'$.providerHandleChain[#-1].handle.nativeId')
                FROM agent_session_records r JOIN journal_chat_state s USING(session_id)
                WHERE s.last_sequence > 0
                """
            for r in db.query(sql) {
                guard let id = r[0].text else { continue }
                let name = r[1].text ?? ""
                let title = name.isEmpty || name.hasPrefix("You are working inside Orca") ? r[2].text ?? id : name
                let sid = r[5].text ?? ""
                if !sid.isEmpty { native.insert(sid) }
                rows.append(HistorySession(sid: id, title: String(title.prefix(160)), cwd: r[3].text ?? "",
                                           updated: date(r[4]), source: "Orca", nativeID: sid))
            }
        }
        for channel in [LingeeChannel.stable, .beta] {
            guard let path = LingeeFind.dbPath(channel), let db = SQLiteRO(path) else { continue }
            for r in db.query("SELECT id,title,directory,time_updated FROM session WHERE parent_id IS NULL") {
                guard let sid = r[0].text else { continue }
                rows.append(HistorySession(sid: sid, title: r[1].text ?? sid, cwd: r[2].text ?? "",
                                           updated: date(r[3]), source: channel.label, path: path))
            }
        }
        if let db = SQLiteRO(harness) {
            for r in db.query("SELECT id,title,directory,time_updated FROM local_session WHERE coalesce(parent_session_id,'')=''") {
                guard let sid = r[0].text else { continue }
                rows.append(HistorySession(sid: sid, title: r[1].text ?? sid, cwd: r[2].text ?? "",
                                           updated: date(r[3]), source: "灵基 CLI"))
            }
        }
        let home = NSHomeDirectory()
        if let db = SQLiteRO(home + "/.codex/state_5.sqlite") {
            for r in db.query("SELECT id,title,cwd,updated_at,rollout_path FROM threads") {
                guard let sid = r[0].text, !native.contains(sid), let path = r[4].text,
                      ["sessions", "archived_sessions"].contains(where: { (path as NSString).standardizingPath.hasPrefix(home + "/.codex/" + $0 + "/") }),
                      path.hasSuffix(".jsonl"), FileManager.default.fileExists(atPath: path) else { continue }
                rows.append(HistorySession(sid: sid, title: String((r[1].text ?? sid).prefix(160)), cwd: r[2].text ?? "",
                                           updated: Date(timeIntervalSince1970: Double(r[3].int ?? 0)), source: "Codex", path: path))
            }
        }
        let root = home + "/.claude/projects"
        let fm = FileManager.default
        for project in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            let dir = root + "/" + project
            for file in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".jsonl") {
                let sid = String(file.dropLast(6))
                let path = dir + "/" + file
                guard !native.contains(sid), let updated = try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date else { continue }
                rows.append(HistorySession(sid: sid, title: project, cwd: project, updated: updated, source: "Claude Code", path: path))
            }
        }
        rows += KiroHistory.list().filter { !native.contains($0.id) }
        return rows.sorted { $0.updated > $1.updated }
    }

    static func date(_ value: SQLVal) -> Date { Date(timeIntervalSince1970: Double(value.int ?? 0) / 1000) }

    static func messages(_ row: HistorySession) -> [ChatMsg] {
        let args: [SQLVal] = [.text(row.sid)]
        switch row.source {
        case "Orca":
            let sql = """
                SELECT item_id,message_role,json_extract(payload_json,'$.observedAt'),
                  json_extract(payload_json,'$.body.blocks')
                FROM journal_items JOIN journal_chat_state USING(session_id,epoch)
                WHERE session_id=?1 AND hidden=0 AND message_role IN ('user','assistant') ORDER BY ordinal
                """
            let result = SQLiteRO(ConvReplyRouter.orcaDB)?.query(sql, args).compactMap { r -> ChatMsg? in
                guard let id = r[0].text, let role = r[1].text, let json = r[3].text,
                      let blocks = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return nil }
                let text = prose(blocks)
                return text.isEmpty ? nil : ChatMsg(id: id, role: role, text: text, at: date(r[2]))
            } ?? []
            return result.isEmpty ? KiroHistory.messages(row.nativeID) : result
        case "灵基", "灵基 Beta":
            guard let db = SQLiteRO(row.path) else { return [] }
            return db.query("SELECT id,json_extract(data,'$.role'),time_created FROM message WHERE session_id=?1 ORDER BY time_created,id", args).compactMap { r in
                guard let id = r[0].text, let role = r[1].text, ["user","assistant"].contains(role) else { return nil }
                let text = RunningReader.messageText(db, id)
                return text.isEmpty ? nil : ChatMsg(id: id, role: role, text: text, at: date(r[2]))
            }
        case "灵基 CLI":
            let sql = """
                SELECT p.id,m.role,m.time_created,json_extract(CAST(p.data AS TEXT),'$.text')
                FROM local_message m JOIN local_message_part p ON p.message_id=m.id AND p.session_id=m.session_id
                WHERE m.session_id=?1 AND p.part_type='text' AND m.role IN ('user','assistant')
                ORDER BY m.time_created,p.seq
                """
            return SQLiteRO(harness)?.query(sql, args).compactMap { r in
                guard let id = r[0].text, let role = r[1].text, let text = r[3].text, !text.isEmpty else { return nil }
                return ChatMsg(id: id, role: role, text: text, at: date(r[2]))
            } ?? []
        case "Codex", "Claude Code":
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: row.path), options: .mappedIfSafe) else { return [] }
            return transcript(data, codex: row.source == "Codex")
        default: return KiroHistory.messages(row.sid).filter { !$0.text.isEmpty }
        }
    }

    static func prose(_ blocks: [[String: Any]]) -> String {
        blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    }

    // 仅在打开详情时解析用户消息和公开回答，不读取工具输出或推理内容用于展示。
    static func transcript(_ data: Data, codex: Bool) -> [ChatMsg] {
        var fallback: [ChatMsg] = []
        let messages: [ChatMsg] = data.split(separator: 10).enumerated().compactMap { i, line in
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
            let text: String, role: String
            if codex {
                guard let p = event["payload"] as? [String: Any] else { return nil }
                if event["type"] as? String == "response_item", p["type"] as? String == "message",
                   let r = p["role"] as? String, ["user","assistant"].contains(r),
                   let blocks = p["content"] as? [[String: Any]] {
                    let visible = blocks.compactMap { block -> String? in
                        guard let kind = block["type"] as? String, ["input_text","output_text"].contains(kind),
                              let value = block["text"] as? String,
                              !value.hasPrefix("<environment_context>"), !value.hasPrefix("# AGENTS.md instructions"),
                              !value.hasPrefix("<turn_aborted>") else { return nil }
                        return value
                    }.joined(separator: "\n")
                    if !visible.isEmpty {
                        fallback.append(ChatMsg(id: String(i), role: r, text: visible, at: RunningReader.isoDate(event["timestamp"] as? String)))
                    }
                    return nil
                }
                guard event["type"] as? String == "event_msg",
                      let kind = p["type"] as? String, ["user_message","agent_message"].contains(kind) else { return nil }
                role = kind == "user_message" ? "user" : "assistant"
                text = p["message"] as? String ?? ""
            } else {
                guard let m = event["message"] as? [String: Any], let r = m["role"] as? String,
                      ["user","assistant"].contains(r), event["isMeta"] as? Bool != true else { return nil }
                role = r
                text = m["content"] as? String ?? prose(m["content"] as? [[String: Any]] ?? [])
            }
            guard !text.isEmpty else { return nil }
            return ChatMsg(id: String(i), role: role, text: text, at: RunningReader.isoDate(event["timestamp"] as? String))
        }
        return messages.isEmpty ? fallback : messages
    }
}
