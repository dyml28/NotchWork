import AppKit
import Foundation
import SQLite3

// MARK: - 「进行中」：各 AI 工具此刻正在跑的会话。全部只读，只看状态和主人自己发的消息，不读 AI 的输出。

/// 一个正在跑的会话
struct RunItem: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case kiro, lingee }
    var id: String            // 来源 + 会话编号，全局唯一
    var kind: Kind
    var tool: String          // Kiro / Orca / Kiro Crew / 灵基 / 灵基 Beta / 灵基 DevOps
    var sessionId: String
    var title: String
    var dir: String
    var since: Date           // 最后一条主人发的消息的时间；没有就用会话创建时间
    var source: String        // Kiro：messages.jsonl 路径；灵基：数据库路径
    var pending: Int = 0      // 灵基：等主人允许执行的命令数
    var taskId: String = ""   // Orca 派给 worker 的会话：任务号
    var parentName: String = ""   // 派活的父会话名，查不到为空
    var parentChat: String = ""   // 父会话的 Orca 编号，能跳过去时才有

    var excerpt = ""
    var project: String { dir.isEmpty ? "" : (dir as NSString).lastPathComponent }
}

/// 主人在会话里发的一条消息（已去掉工具自动拼上去的说明）
struct RunMsg: Identifiable, Hashable, Sendable {
    var id: String
    var at: Date
    var text: String
}

@MainActor
final class RunningStore: ObservableObject {
    static let shared = RunningStore()

    @Published private(set) var items: [RunItem] = []
    @Published private(set) var codexTitles: [String: String] = [:]
    @Published private(set) var loaded = false
    @Published private(set) var messages: [String: [RunMsg]] = [:]
    @Published private(set) var msgLoading: Set<String> = []

    private var panelOpen = false
    private var timer: Timer?
    private var started = false
    private var refreshing = false

    var count: Int { items.count }

    /// 这个会话在「对话跟进」登记里属于哪件工作（按会话编号对）
    func workName(_ it: RunItem) -> String? {
        Store.shared.data.conversations.last(where: { $0.session == it.sessionId })?.work
    }

    // 面板打开 5 秒刷一次，关着 30 秒一次（小龙上的数字要用）
    func start() {
        guard !started else { return }
        started = true
        refresh(); schedule()
    }
    func setPanelOpen(_ open: Bool) {
        guard open != panelOpen else { return }
        panelOpen = open
        schedule()
        if open { refresh() }
    }
    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: panelOpen ? 5 : 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = panelOpen ? 1 : 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        Task.detached(priority: .utility) {
            let list = RunningReader.scan()
            let titles = CodexRunning.titles()
            await MainActor.run {
                let s = RunningStore.shared
                if s.codexTitles != titles { s.codexTitles = titles }
                if s.items != list { s.items = list }
                // 没变就不重新赋值：每赋一次值，盯着它的界面都要重画一遍
                if !s.loaded { s.loaded = true }
                s.refreshing = false
            }
        }
    }

    /// 点开详情时才读这个会话里主人发的消息
    func loadMessages(_ it: RunItem) {
        guard !msgLoading.contains(it.id) else { return }
        msgLoading.insert(it.id)
        Task.detached(priority: .userInitiated) {
            let list = RunningReader.userMessages(it)
            await MainActor.run {
                let s = RunningStore.shared
                s.messages[it.id] = list
                s.msgLoading.remove(it.id)
            }
        }
    }
}

// MARK: - 读取各工具的记录（在后台线程里调用）

enum RunningReader {
    /// 没有进程记录（lease）的 Kiro 会话，最近多久没动静就不算在跑
    static let quietLimit: TimeInterval = 30 * 60
    static let maxMessages = 80
    static let maxTextLen = 20_000

    static func scan() -> [RunItem] {
        var all = scanKiro()
        for (label, db) in lingeeDBs() { all += scanLingee(label: label, db: db) }
        markPending(&all)
        return all.sorted { $0.since > $1.since }
    }

    static func userMessages(_ it: RunItem) -> [RunMsg] {
        switch it.kind {
        case .kiro: return Array(KiroMessages.load(path: it.source).suffix(maxMessages).reversed())
        case .lingee: return lingeeMessages(db: it.source, session: it.sessionId)
        }
    }

    // MARK: Kiro

    private static let kiroHome = NSHomeDirectory() + "/.kiro"

    static func pidAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func isoDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        if let d = isoFrac.date(from: s) { return d }
        return isoPlain.date(from: s)
    }
    // 建格式器很贵，建一次反复用（这个类型本身可以跨线程用）
    nonisolated(unsafe) private static let isoFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    nonisolated(unsafe) private static let isoPlain: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()

    /// 子代理会话的标题是这两种开头（AI 自己派出去干活的，不单独列）
    /// 「助手」页签自己开的会话（总管和各个 bot）不算在「进行中」里
    static func isAssistant(_ dir: String) -> Bool {
        let w = AssistFiles.work
        return !dir.isEmpty && (dir == w || dir.hasPrefix(w + "/") || ("/private" + dir) == w || dir == "/private" + w)
    }

    static func isSubAgent(_ title: String) -> Bool {
        title.hasPrefix("[AGENT SYSTEM PROMPT]") || title.hasPrefix("[SESSION CONTEXT")
    }

    /// 读目录很贵（Kiro 的会话目录有几百个子目录、几千个会话）。子目录没变（修改时间一样）就用上次列出来的结果；
    /// 目录里新建会话时它的修改时间会变，所以新会话照样能发现。
    private static let listLock = NSLock()
    nonisolated(unsafe) private static var listCache: [String: (mtime: timespec, names: [String])] = [:]
    static func mtimeOf(_ path: String) -> timespec? {
        var st = stat()
        return stat(path, &st) == 0 ? st.st_mtimespec : nil
    }
    static func cachedList(_ dir: String) -> [String]? {
        guard let mt = mtimeOf(dir) else { return nil }
        listLock.lock()
        if let c = listCache[dir], c.mtime.tv_sec == mt.tv_sec, c.mtime.tv_nsec == mt.tv_nsec { listLock.unlock(); return c.names }
        listLock.unlock()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        listLock.lock(); listCache[dir] = (mt, names); listLock.unlock()
        return names
    }

    static func scanKiro() -> [RunItem] {
        let fm = FileManager.default
        let root = kiroHome + "/sessions"
        guard let hashes = cachedList(root) else { return [] }

        // 有进程记录的会话：进程还在才算
        var lease: [String: (alive: Bool, client: String)] = [:]
        let ld = kiroHome + "/session-leases"
        for f in (try? fm.contentsOfDirectory(atPath: ld)) ?? [] where f.hasSuffix(".lease") {
            guard let d = fm.contents(atPath: ld + "/" + f),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            let pid = (j["pid"] as? NSNumber)?.int32Value ?? 0
            lease[String(f.dropLast(6))] = (pidAlive(pid), (j["clientName"] as? String) ?? "")
        }

        let now = Date()
        var out: [RunItem] = []
        for h in hashes {
            let hd = root + "/" + h
            guard let subs = cachedList(hd) else { continue }
            for s in subs where s.hasPrefix("sess_") {
                let l = lease[s]
                if let l, !l.alive { continue }                       // 进程已经不在：不算在跑
                let sj = hd + "/" + s + "/session.json"
                // 只取修改时间：直接问系统，比 FileManager 取全套属性快得多
                let mtime = mtimeOf(sj).map { Date(timeIntervalSince1970: Double($0.tv_sec) + Double($0.tv_nsec) / 1e9) }
                // 没有进程记录的，session.json 太久没动就不用打开看了
                if l == nil, let mt = mtime, now.timeIntervalSince(mt) > quietLimit { continue }
                guard let d = fm.contents(atPath: sj),
                      let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      (j["status"] as? String) == "in_progress" else { continue }
                let title = (j["title"] as? String) ?? ""
                if isSubAgent(title) { continue }
                if isAssistant((j["workspacePaths"] as? [String])?.first ?? "") { continue }
                let modified = isoDate(j["lastModifiedAt"] as? String) ?? mtime ?? .distantPast
                if l == nil, now.timeIntervalSince(max(modified, mtime ?? .distantPast)) > quietLimit { continue }
                let created = isoDate(j["createdAt"] as? String) ?? modified
                let msgPath = hd + "/" + s + "/messages.jsonl"
                let (msgs, disp) = KiroMessages.loadWithDispatch(path: msgPath)
                let last = msgs.last?.at
                let ws = (j["workspacePaths"] as? [String])?.first ?? ""
                let tool: String
                switch l?.client {
                case "orca": tool = "Orca"
                case "kirocrew": tool = "Kiro Crew"
                default: tool = "Kiro"
                }
                var it = RunItem(id: "kiro:" + s, kind: .kiro, tool: tool, sessionId: s,
                                 title: title.isEmpty ? "（没有标题）" : title, dir: ws,
                                 since: last ?? created, source: msgPath)
                it.excerpt = String((msgs.last?.text ?? "").prefix(160))
                // Orca 派给 worker 的：标题换成中文任务名，记下派活的父会话
                if let disp {
                    it.taskId = disp.taskId
                    if let t = OrcaLookup.title(for: disp) { it.title = t }
                    if let p = OrcaLookup.parent(disp.coordinator) { it.parentName = p.name; it.parentChat = p.chat }
                }
                out.append(it)
            }
        }
        return out
    }

    // MARK: 灵基

    /// 各通道此刻在用的会话库：按 current-profile.json 找当前账号的 profile 目录（旧的 ~/.lingeebuild/data 是旧库，不再读）。
    /// DevOps 渠道的目录没验证过，先沿用旧位置只读展示，不能回复
    static func lingeeDBs() -> [(String, String)] {
        var out: [(String, String)] = []
        for ch in [LingeeChannel.stable, .beta] { if let db = LingeeFind.dbPath(ch) { out.append((ch.label, db)) } }
        let dv = NSHomeDirectory() + "/.lingeebuild-devops/data/lingeebuild.db"
        if FileManager.default.fileExists(atPath: dv) { out.append(("灵基 DevOps", dv)) }
        return out
    }

    /// 灵基开着时，问一下哪些在跑的会话有命令等主人允许（按会话目录各问一次）
    static func markPending(_ items: inout [RunItem]) {
        for ch in [LingeeChannel.stable, .beta] {
            let idx = items.indices.filter { items[$0].kind == .lingee && items[$0].tool == ch.label }
            if idx.isEmpty { continue }
            guard let inst = LingeeFind.instance(ch) else { continue }
            var cache: [String: [LingeePerm]] = [:]
            for i in idx {
                let d = items[i].dir
                if cache[d] == nil { cache[d] = LingeeAPI.permissions(inst, directory: d) ?? [] }
                items[i].pending = cache[d]!.filter { $0.sessionId == items[i].sessionId }.count
            }
        }
    }

    static func scanLingee(label: String, db path: String) -> [RunItem] {
        guard FileManager.default.fileExists(atPath: path), let db = SQLiteRO(path) else { return [] }
        let nowMs = Date().timeIntervalSince1970 * 1000
        // 只看主会话（没有 parent_id）、没归档、最近 30 分钟内有动静的
        let rows = db.query("SELECT id, title, directory, time_created FROM session WHERE parent_id IS NULL AND time_archived IS NULL AND time_updated > ?1",
                            [.int(Int64(nowMs - quietLimit * 1000))])
        var out: [RunItem] = []
        for r in rows {
            guard let sid = r[0].text else { continue }
            if isAssistant(r[2].text ?? "") { continue }
            // 最后一条消息：用户发的，或 AI 还没写完的，就是在跑
            let last = db.query("SELECT json_extract(data,'$.role'), json_extract(data,'$.time.completed'), time_created FROM message WHERE session_id = ?1 ORDER BY time_created DESC, id DESC LIMIT 1", [.text(sid)])
            guard let m = last.first, let role = m[0].text else { continue }
            let running = role == "user" || (role == "assistant" && m[1].isNull)
            if !running { continue }
            let lastUser = db.query("SELECT time_created, id FROM message WHERE session_id = ?1 AND json_extract(data,'$.role') = 'user' ORDER BY time_created DESC LIMIT 1", [.text(sid)])
            let ms = lastUser.first?[0].int ?? r[3].int ?? Int64(nowMs)
            out.append(RunItem(id: "lingee:" + path + ":" + sid, kind: .lingee, tool: label, sessionId: sid,
                               title: r[1].text ?? "", dir: r[2].text ?? "",
                               since: Date(timeIntervalSince1970: Double(ms) / 1000), source: path,
                               excerpt: lastUser.first?[1].text.map { String(messageText(db, $0).prefix(160)) } ?? ""))
        }
        return out
    }

    private static func messageText(_ db: SQLiteRO, _ mid: String) -> String {
        var texts: [String] = []
        for p in db.query("SELECT data FROM part WHERE message_id = ?1 ORDER BY id", [.text(mid)]) {
            guard let s = p[0].text, let d = s.data(using: .utf8),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  (j["type"] as? String) == "text",
                  (j["synthetic"] as? Bool) != true, (j["ignored"] as? Bool) != true,
                  let t = j["text"] as? String else { continue }
            texts.append(t)
        }
        return texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lingeeMessages(db path: String, session: String) -> [RunMsg] {
        guard let db = SQLiteRO(path) else { return [] }
        let ms = db.query("SELECT id, time_created FROM message WHERE session_id = ?1 AND json_extract(data,'$.role') = 'user' ORDER BY time_created DESC LIMIT ?2",
                          [.text(session), .int(Int64(maxMessages))])
        var out: [RunMsg] = []
        for m in ms {
            guard let mid = m[0].text else { continue }
            let text = messageText(db, mid)
            if text.isEmpty { continue }
            out.append(RunMsg(id: mid, at: Date(timeIntervalSince1970: Double(m[1].int ?? 0) / 1000), text: String(text.prefix(maxTextLen))))
        }
        return out
    }
}

// MARK: - Kiro 的消息记录：只挑主人发的话，文件可能上百 MB，所以边读边挑，并记住读到哪里

enum KiroMessages {
    private struct Entry { var offset: UInt64 = 0; var msgs: [RunMsg] = []; var dispatch: OrcaDispatch? = nil }
    private static var cache: [String: Entry] = [:]
    private static let lock = NSLock()
    private static let marker = Data("\"type\":\"user\"".utf8)

    static func load(path: String) -> [RunMsg] { loadWithDispatch(path: path).0 }

    /// 同时给出会话里最近一条 Orca 派工说明解析出的任务号和父会话（跟着读消息顺手解析，每行只解析一次）
    static func loadWithDispatch(path: String) -> ([RunMsg], OrcaDispatch?) {
        lock.lock(); defer { lock.unlock() }
        var e = cache[path] ?? Entry()
        guard let fh = FileHandle(forReadingAtPath: path) else { return ([], nil) }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        if size < e.offset { e = Entry() }              // 文件变短了：重新读
        if size > e.offset {
            var pending = Data()
            var pos = e.offset
            try? fh.seek(toOffset: pos)
            while pos < size {
                let chunk = (try? fh.read(upToCount: 8 << 20)) ?? Data()
                if chunk.isEmpty { break }
                pos += UInt64(chunk.count)
                pending.append(chunk)
                var start = pending.startIndex
                while let nl = pending[start...].firstIndex(of: 10) {
                    handle(pending[start..<nl], &e)
                    start = pending.index(after: nl)
                }
                pending = Data(pending[start...])
            }
            e.offset = pos - UInt64(pending.count)       // 最后一行没写完就下次再读
        }
        cache[path] = e
        // 缓存里最多留最近 200 条，别越攒越大
        if cache[path]!.msgs.count > 200 { cache[path]!.msgs.removeFirst(cache[path]!.msgs.count - 200) }
        return (cache[path]!.msgs, cache[path]!.dispatch)
    }

    private static func handle(_ line: Data, _ e: inout Entry) {
        guard line.range(of: marker) != nil,
              let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let p = j["payload"] as? [String: Any], (p["type"] as? String) == "user",
              let raw = p["content"] as? String else { return }
        if let d = OrcaLookup.parse(raw) { e.dispatch = d }
        let text = cleanUserText(raw)
        if text.isEmpty { return }
        let at = RunningReader.isoDate(j["timestamp"] as? String) ?? Date()
        e.msgs.append(RunMsg(id: (j["id"] as? String) ?? UUID().uuidString, at: at, text: String(text.prefix(RunningReader.maxTextLen))))
    }
}

/// 去掉工具自动拼在消息前面的说明，只留主人自己写的话（去完是空的就返回空）
func cleanUserText(_ raw: String) -> String {
    var t = raw
    // <session_context> 之类的块
    for tag in ["session_context", "system-reminder"] {
        while let a = t.range(of: "<\(tag)>"), let b = t.range(of: "</\(tag)>", range: a.upperBound..<t.endIndex) {
            t.removeSubrange(a.lowerBound..<b.upperBound)
        }
    }
    t = t.trimmingCharacters(in: .whitespacesAndNewlines)
    // Orca 拼的 "[Orca: ...]" 说明：带 <<< >>> 的取最后一个 >>> 之后，不带的取第一个 "]" 加空行之后
    var guardN = 0
    while t.hasPrefix("[Orca"), guardN < 6 {
        guardN += 1
        if let r = t.range(of: "\n>>>", options: .backwards) {
            t = String(t[r.upperBound...])
        } else if let r = t.range(of: "]\n\n") {
            t = String(t[r.upperBound...])
        } else { t = "" }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // 别的会话/协调者发来的消息，不是主人写的
    if t.hasPrefix("────") || t.hasPrefix("[AGENT SYSTEM PROMPT]") { return "" }
    // Orca 派给 worker 的任务：前面是一大段命令说明，只留 === TASK === 之后的任务正文
    if t.hasPrefix("You are working inside Orca") {
        guard let r = t.range(of: "=== TASK ===") else { return "" }
        t = String(t[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("You have new orchestration messages") { return "" }
    }
    return t
}

// MARK: - 只读打开 SQLite（灵基正在用这个库，绝不写）

enum SQLVal: Sendable {
    case int(Int64), text(String), null
    var text: String? { if case .text(let s) = self { return s }; return nil }
    var int: Int64? { if case .int(let i) = self { return i }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }
}

final class SQLiteRO {
    private var db: OpaquePointer?
    init?(_ path: String) {
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) != SQLITE_OK { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 1500)
    }
    deinit { sqlite3_close(db) }

    func query(_ sql: String, _ args: [SQLVal] = []) -> [[SQLVal]] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let n = Int32(i + 1)
            switch a {
            case .int(let v): sqlite3_bind_int64(st, n, v)
            case .text(let s): sqlite3_bind_text(st, n, s, -1, transient)
            case .null: sqlite3_bind_null(st, n)
            }
        }
        var rows: [[SQLVal]] = []
        while sqlite3_step(st) == SQLITE_ROW {
            var r: [SQLVal] = []
            for c in 0..<sqlite3_column_count(st) {
                switch sqlite3_column_type(st, c) {
                case SQLITE_INTEGER: r.append(.int(sqlite3_column_int64(st, c)))
                case SQLITE_NULL: r.append(.null)
                default: r.append(sqlite3_column_text(st, c).map { .text(String(cString: $0)) } ?? .null)
                }
            }
            rows.append(r)
        }
        return rows
    }
}
