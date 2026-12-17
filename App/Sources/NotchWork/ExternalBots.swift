import Foundation

// MARK: - 外部 bot：主人在客户端「助手」页手动注册进来的别处的 bot，给总管和本地 bot 调度
// 来源两种：
//   - Orca 的 bot：名单来自 orca bot list --json；调用时在它的主工作区新开一个对话（agent launch），或接着上次那个对话（agent send + agent wait），
//     读回它最后一条回复（agent read）。命令在 Orca 外面跑，不依赖 ORCA_* 环境变量（桌宠自己起的进程把它们去掉）。
//   - 灵基 Build 的智能体：名单来自 build options 的 conversation.experts，每个智能体单独注册成一个 bot；调用复用 BuildRuntime.chat
//     （指定这个智能体、完全权限）。Build 不能接着某个会话说，接着聊 = 带上最近几轮摘要新开。
// 没注册的一律调不到：名单（总管看的、bot 看的、bot ask 认的）只有本地 bot + 这里登记的。
// 登记存在 <数据目录>/assistant/external.json；每个外部 bot 在每个对话（页签主对话、云之家每个对话线程）里最近用的对话
// 存在 assistant/external-sessions.json，总管据此判断「接着上次那个对话」还是新开。

enum ExtSource: String, Codable, CaseIterable, Identifiable {
    case orca, build
    var id: String { rawValue }
    var label: String { self == .orca ? "Orca bot" : "灵基 Build 智能体" }
    var short: String { self == .orca ? "Orca" : "Build" }
}

/// 一个注册进来的外部 bot
struct ExtBot: Codable, Equatable, Identifiable {
    /// 桌宠自己的键（x 开头 + 8 位），总管分派时写它；界面上不出现
    var key: String
    var source: ExtSource
    /// 对方那边的编号：Orca bot 的 id / Build 智能体的 ai_partner_id
    var ref: String
    /// 对方那边的名字（Orca 按名字找它的工作区）
    var refName: String
    /// 在桌宠里显示的名字和职责（主人可改）
    var name: String
    var brief: String
    /// Orca bot 用的 agent（通常 kiro）
    var agent: String? = nil
    var added = Date()
    var id: String { key }

    var spec: HelperSpec { HelperSpec(key: key, name: name, brief: brief, caps: [], builtin: false, source: source) }
}

/// 添加时可选的一个对象（两个来源统一成一样的）
struct ExtCandidate: Equatable, Identifiable {
    var source: ExtSource
    var ref: String
    var name: String
    var desc: String
    var agent: String? = nil
    /// 选不了 / 要注意的一句（没装、暂停了）
    var note: String? = nil
    var id: String { source.rawValue + ":" + ref }
}

enum ExternalBots {
    static var path: String { (AssistFiles.dir as NSString).appendingPathComponent("external.json") }

    private static let lock = NSLock()
    private static var cache: (at: Date, file: String, list: [ExtBot]) = (.distantPast, "", [])

    /// 现在登记的全部（短缓存 2 秒，名单每句话都要读）
    static func all() -> [ExtBot] {
        lock.lock(); let c = cache; lock.unlock()
        if c.file == path, Date().timeIntervalSince(c.at) < 2 { return c.list }
        var list: [ExtBot] = []
        if let d = FileManager.default.contents(atPath: path) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            list = ((try? dec.decode([ExtBot].self, from: d)) ?? []).filter { AssistFiles.validKey($0.key) }
        }
        lock.lock(); cache = (Date(), path, list); lock.unlock()
        return list
    }
    static func get(_ key: String) -> ExtBot? { all().first { $0.key == key } }
    static func isExternal(_ key: String) -> Bool { get(key) != nil }

    private static func write(_ list: [ExtBot]) throws {
        try FileManager.default.createDirectory(atPath: AssistFiles.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try enc.encode(list).write(to: URL(fileURLWithPath: path), options: .atomic)
        lock.lock(); cache = (Date(), path, list); lock.unlock()
        AssistFiles.forgetNames()
    }

    /// 已经登记过的对象（同一来源同一编号只能登记一次）
    static func registered(_ c: ExtCandidate) -> ExtBot? { all().first { $0.source == c.source && $0.ref == c.ref } }

    /// 登记一个。名字和别的 bot 撞了就自动加上来源（研发助手（Orca）），再撞就加序号；返回它的键
    @discardableResult
    static func add(_ c: ExtCandidate) throws -> String {
        if let x = registered(c) { throw BotAdmin.Failure.reason("「\(x.name)」已经添加过了") }
        var list = all()
        var key = ""
        repeat { key = "x" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased() }
        while list.contains { $0.key == key } || FileManager.default.fileExists(atPath: BotAdmin.basePath(key))
        let base = String(c.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(18))
        var name = base.isEmpty ? c.ref : base
        if BotAdmin.checkName(name) != nil { name = base + "（\(c.source.short)）" }
        var i = 2
        while BotAdmin.checkName(name) != nil, i < 50 { name = base + "（\(c.source.short)\(i)）"; i += 1 }
        list.append(ExtBot(key: key, source: c.source, ref: c.ref, refName: c.name, name: name, brief: c.desc, agent: c.agent))
        try write(list)
        return key
    }

    /// 改名字 / 职责。名字不合法时返回原因、名字不改（职责照存）
    @discardableResult
    static func update(_ key: String, name: String, brief: String) throws -> String? {
        var list = all()
        guard let i = list.firstIndex(where: { $0.key == key }) else { throw BotAdmin.Failure.reason("这个外部 bot 已经移除了") }
        let n = name.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let why = BotAdmin.checkName(n, except: key)
        if why == nil { list[i].name = n }
        list[i].brief = brief
        if list != all() { try write(list) }
        return why
    }

    /// 对方改了名字（Orca 里按名字找工作区）：记下新名字
    static func noteRefName(_ key: String, _ n: String) {
        var list = all()
        guard let i = list.firstIndex(where: { $0.key == key }), list[i].refName != n, !n.isEmpty else { return }
        list[i].refName = n
        try? write(list)
    }

    static func remove(_ key: String) throws {
        var list = all()
        guard list.contains(where: { $0.key == key }) else { throw BotAdmin.Failure.reason("这个外部 bot 已经移除了") }
        list.removeAll { $0.key == key }
        try write(list)
        ExtMemory.forget(key)
    }

    /// 名单里那一行后面标的来源
    static func tag(_ s: ExtSource?) -> String { s.map { "，外部 · \($0.label)" } ?? "" }

    // MARK: 给总管的规则（有外部 bot 时才加，不依赖总管说明文件，主人改过总管说明也照样有）
    static func bossRules(_ list: [ExtBot] = all()) -> String {
        guard !list.isEmpty else { return "" }
        return """


        ## 外部 bot
        名单里标「外部」的，是主人在设置里手动添加进来的别处的 bot（Orca 里的 bot、灵基 Build 的智能体）。它们按自己那边的规矩和权限做事，桌宠只把任务转给它、把它的回复交回给你。
        - 分派写法和本地 bot 一样，bot 写它的键。主人没添加的外部 bot 不在名单里，不要分派，也不要编一个出来。
        - 外部 bot 看不到主人原话和之前的对话，task 照样写清关键信息；要只读的就在 task 里写明「只读，不要改」。
        - 是接着它上次在做的同一件事（追问、补充、回答它提的问题），在那条任务里加 "continue":true，桌宠会续到它上次那个对话；新的事不加，桌宠新开对话。每轮会告诉你哪些外部 bot 有「可以接着的对话」，没列出来的就只能新开。
        - 外部 bot 回复里要主人确认的，照常转述给主人；主人回了，再分派给同一个外部 bot 并加 "continue":true。
        """
    }
}

// MARK: - 每个外部 bot 在每个对话里最近用的对话

struct ExtConv: Codable, Equatable {
    struct Turn: Codable, Equatable { var task: String; var reply: String; var at: Date }
    /// Orca 的对话编号（Build 没有，空着）
    var session: String?
    var turns: [Turn]
    var at: Date
}

enum ExtMemory {
    static var path: String { (AssistFiles.dir as NSString).appendingPathComponent("external-sessions.json") }
    /// 多久以前的不再提议接着（太久了总管多半也不该接）
    static let ttl: TimeInterval = 3 * 86400
    static let keepTurns = 3

    /// scope：页签主对话是空串，云之家每个对话线程是它的编号
    private static var mem: [String: [String: ExtConv]]? = nil
    private static func load() -> [String: [String: ExtConv]] {
        if let m = mem { return m }
        var m: [String: [String: ExtConv]] = [:]
        if let d = FileManager.default.contents(atPath: path) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            m = (try? dec.decode([String: [String: ExtConv]].self, from: d)) ?? [:]
        }
        mem = m
        return m
    }
    private static func save(_ m: [String: [String: ExtConv]]) {
        mem = m
        try? FileManager.default.createDirectory(atPath: AssistFiles.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.sortedKeys]
        if let d = try? enc.encode(m) { try? d.write(to: URL(fileURLWithPath: path), options: .atomic) }
    }
    /// 测试用：换了数据目录后重新读
    static func reset() { mem = nil }

    static func get(_ scope: String, _ key: String, now: Date = Date()) -> ExtConv? {
        guard let c = load()[scope]?[key], now.timeIntervalSince(c.at) < ttl else { return nil }
        return c
    }

    /// 记一轮：session 有值 = 这次用的 Orca 对话（新开的就换成新的）；fresh = 这次是新开的，旧几轮不要了
    static func record(_ scope: String, _ key: String, session: String?, task: String, reply: String, fresh: Bool, now: Date = Date()) {
        var m = load()
        var c = (fresh ? nil : m[scope]?[key]) ?? ExtConv(session: nil, turns: [], at: now)
        if let s = session, !s.isEmpty { c.session = s }
        c.turns.append(.init(task: String(task.prefix(300)), reply: String(reply.prefix(600)), at: now))
        c.turns = Array(c.turns.suffix(keepTurns))
        c.at = now
        m[scope, default: [:]][key] = c
        // 清掉过期的，最多留 40 个对话
        for (s, v) in m { let k = v.filter { now.timeIntervalSince($0.value.at) < ttl }; m[s] = k.isEmpty ? nil : k }
        if m.count > 40 {
            let old = m.sorted { ($0.value.values.map(\.at).max() ?? .distantPast) < ($1.value.values.map(\.at).max() ?? .distantPast) }.prefix(m.count - 40)
            for (s, _) in old { m[s] = nil }
        }
        save(m)
    }

    static func forget(_ key: String) {
        var m = load()
        for s in m.keys { m[s]?[key] = nil }
        save(m)
    }

    /// 这一轮可以接着的：续还是新开，总管说了算；只有它上次真有对话可接（Orca 有对话号 / Build 有前几轮）才算能接
    static func resolve(_ scope: String, _ bot: ExtBot, cont: Bool?, now: Date = Date()) -> ExtConv? {
        guard cont == true, let c = get(scope, bot.key, now: now) else { return nil }
        if bot.source == .orca { return (c.session ?? "").isEmpty ? nil : c }
        return c.turns.isEmpty ? nil : c
    }

    /// 告诉总管：哪些外部 bot 在这个对话里有可以接着的对话、上次在做什么
    static func bossNote(_ scope: String, bots: [ExtBot] = ExternalBots.all(), now: Date = Date()) -> String {
        let lines = bots.compactMap { b -> String? in
            guard let c = get(scope, b.key, now: now), let last = c.turns.last else { return nil }
            if b.source == .orca && (c.session ?? "").isEmpty { return nil }
            let mins = Int(now.timeIntervalSince(c.at) / 60)
            let ago = mins < 1 ? "刚才" : mins < 60 ? "\(mins) 分钟前" : mins < 1440 ? "\(mins / 60) 小时前" : "\(mins / 1440) 天前"
            let rep = last.reply.replacingOccurrences(of: "\n", with: " ").prefix(80)
            return "- \(b.key)（\(b.name)）：上次在做「\(last.task.replacingOccurrences(of: "\n", with: " ").prefix(80))」（\(ago)），它回的是「\(rep)」"
        }
        guard !lines.isEmpty else { return "" }
        return "（可以接着的外部 bot 对话——分派给它们时，是接着这件事就在任务里加 \"continue\":true，新的事不加：\n" + lines.joined(separator: "\n") + "）\n"
    }

    /// Build 接着聊：把前几轮写成补充上下文
    static func recap(_ c: ExtConv) -> String {
        c.turns.map { "主人那边交给你：\($0.task)\n你回的：\($0.reply)" }.joined(separator: "\n\n")
    }
}

// MARK: - Orca bot：名单和调用

struct OrcaFail: Error, Equatable {
    var message: String
    /// 已经开了 / 用着的对话（超时、停止时也记下，下次还能接着）
    var session: String? = nil
}

enum OrcaRun {
    /// 测试用：换成假的 orca
    static var exeOverride: String? = nil
    /// 新开对话后多久看一次进度
    static var pollEvery: TimeInterval = 3
    /// 新开的对话一开始可能还显示上一次的「done」：至少等这么久、或看到它在做，才信它说的 done
    static var settle: TimeInterval = 15
}

enum OrcaBots {
    static var exe: String { OrcaRun.exeOverride ?? OrcaApp.exe }
    static var usable: Bool { OrcaRun.exeOverride != nil ? FileManager.default.isExecutableFile(atPath: exe) : OrcaApp.installed }

    struct Reply: Equatable { var text: String; var session: String; var note: String? = nil; var waiting = false }
    struct Out { var code: Int32; var json: [String: Any]?; var err: String; var timedOut: Bool; var stopped: Bool }

    /// 跑一条 orca 命令（不经过 shell，去掉 ORCA_* 环境变量：桌宠是在 Orca 外面叫它）
    static func run(_ args: [String], timeout: TimeInterval, cancel: BuildCancel? = nil) async -> Out {
        if cancel?.stopped == true { return Out(code: -1, json: nil, err: "", timedOut: false, stopped: true) }
        var env = ActionProc.env()
        for k in env.keys where k.hasPrefix("ORCA_") { env[k] = nil }
        let o = await ActionProc.run(exe, args, cwd: NSTemporaryDirectory(), env: env, timeout: timeout, register: { p in cancel?.add(p) })
        let j = (try? JSONSerialization.jsonObject(with: o.out)) as? [String: Any]
        return Out(code: o.code, json: j, err: String(decoding: o.err, as: UTF8.self), timedOut: o.timedOut, stopped: cancel?.stopped == true)
    }

    /// 失败时翻成主人看得懂的一句
    static func why(_ o: Out) -> String {
        if o.stopped { return "已停止" }
        if o.timedOut { return "orca 命令没回应" }
        var msg = ((o.json?["error"] as? [String: Any])?["message"] as? String) ?? ""
        if msg.isEmpty { msg = o.err.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "" }
        let l = msg.lowercased()
        let down = ["not running", "econnrefused", "no running", "isn't running", "is not running", "cannot connect", "could not connect", "runtime unavailable", "not reachable"]
        if down.contains(where: { l.contains($0) }) { return "Orca 没开：先打开 Orca 再试" }
        return msg.isEmpty ? "orca 命令没跑成功（退出码 \(o.code)）" : msg
    }
    static func result(_ o: Out) -> [String: Any]? {
        guard o.code == 0, let j = o.json, (j["ok"] as? Bool) != false else { return nil }
        return j["result"] as? [String: Any]
    }

    // MARK: 解析（单独拿出来，单测直接喂 JSON）

    static func parseBots(_ r: [String: Any]) -> [ExtCandidate] {
        ((r["bots"] as? [[String: Any]]) ?? []).compactMap { b in
            guard let id = b["id"] as? String, let n = b["name"] as? String, !id.isEmpty, !n.isEmpty else { return nil }
            let paused = (b["paused"] as? Bool) == true
            return ExtCandidate(source: .orca, ref: id, name: n, desc: ((b["specialty"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                agent: (b["agent"] as? String).flatMap { $0.isEmpty ? nil : $0 }, note: paused ? "在 Orca 里暂停了" : nil)
        }
    }
    /// bot 的主工作区：worktree ps 里 bot==名字 且 botHome 的那个
    static func parseHome(ps r: [String: Any], bot: String) -> String? {
        ((r["worktrees"] as? [[String: Any]]) ?? []).first { ($0["bot"] as? String) == bot && ($0["botHome"] as? Bool) == true }?["worktreeId"] as? String
    }
    /// 退路：agent list 里 workspace==名字 的文件夹工作区
    static func parseHome(agents r: [String: Any], bot: String) -> String? {
        ((r["agents"] as? [[String: Any]]) ?? []).compactMap { a -> String? in
            guard (a["workspace"] as? String) == bot, let w = a["worktreeId"] as? String, w.hasPrefix("folder:") else { return nil }
            return w
        }.first
    }
    static func parseLaunch(_ r: [String: Any]) -> String? {
        let o = r["outcome"] as? [String: Any]
        let s = (o?["sessionId"] as? String) ?? (o?["orcaSessionId"] as? String) ?? (r["sessionId"] as? String) ?? (r["orcaSessionId"] as? String)
        return s.map(bare).flatMap { $0.isEmpty ? nil : $0 }
    }
    static func parseSend(_ r: [String: Any]) -> String? {
        ((r["receipt"] as? [String: Any])?["requestId"] as? String) ?? (r["requestId"] as? String)
    }
    static func parseState(_ r: [String: Any]) -> String? {
        if let p = (r["places"] as? [[String: Any]])?.first, let s = p["state"] as? String { return s }
        return r["state"] as? String
    }
    /// 读回它对我们这条消息的回复：找到我们发的那条（按开头对），取它后面最后一条 assistant 消息；找不到就从最后一条主人消息往后找
    static func lastReply(_ r: [String: Any], sent: String?) -> String? {
        let es = (r["entries"] as? [[String: Any]]) ?? []
        func isUser(_ e: [String: Any]) -> Bool { (e["kind"] as? String) == "message" && (e["role"] as? String) == "user" }
        let head = (sent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)
        var start = -1
        if !head.isEmpty { start = es.lastIndex { isUser($0) && ((($0["text"] as? String) ?? "").contains(head)) } ?? -1 }
        if start < 0 { start = es.lastIndex(where: isUser) ?? -1 }
        guard start >= 0 || !es.isEmpty else { return nil }
        let after = es.suffix(from: start + 1)
        let t = after.last { ($0["kind"] as? String) == "message" && ($0["role"] as? String) == "assistant" && !((($0["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }?["text"] as? String
        return t?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func bare(_ s: String) -> String { s.hasPrefix("orca_session_id:") ? String(s.dropFirst("orca_session_id:".count)) : s }

    // MARK: 名单

    static func candidates(cancel: BuildCancel? = nil) async -> Result<[ExtCandidate], OrcaFail> {
        guard usable else { return .failure(OrcaFail(message: OrcaApp.missing)) }
        let o = await run(["bot", "list", "--json"], timeout: 20, cancel: cancel)
        guard let r = result(o) else { return .failure(OrcaFail(message: why(o))) }
        return .success(parseBots(r))
    }

    // MARK: 一次调用

    /// 把 message 交给这个 Orca bot：session 有值就接着那个对话，没有（或接不上）就在它的主工作区新开一个；等它回完，读回回复
    static func ask(_ bot: ExtBot, message: String, session: String?, timeout: TimeInterval, cancel: BuildCancel?) async -> Result<Reply, OrcaFail> {
        guard usable else { return .failure(OrcaFail(message: OrcaApp.missing)) }
        // 先确认它还在（按编号找，找不到再按名字），顺带拿最新的名字和 agent
        let lo = await run(["bot", "list", "--json"], timeout: 20, cancel: cancel)
        guard let lr = result(lo) else { return .failure(OrcaFail(message: why(lo))) }
        let bots = parseBots(lr)
        guard let me = bots.first(where: { $0.ref == bot.ref }) ?? bots.first(where: { $0.name == bot.refName }) else {
            return .failure(OrcaFail(message: "Orca 里已经没有「\(bot.refName)」这个 bot 了（可能被删了）：到客户端「助手」页把它移除，或重新添加"))
        }
        if me.note != nil { return .failure(OrcaFail(message: "「\(me.name)」在 Orca 里暂停了，先在 Orca 里恢复它")) }
        if me.name != bot.refName { ExternalBots.noteRefName(bot.key, me.name) }
        let deadline = Date().addingTimeInterval(timeout)
        var note: String? = nil
        if let s = session, !s.isEmpty {
            switch await continueChat(s, message: message, deadline: deadline, cancel: cancel, name: me.name) {
            case .success(let r): return .success(r)
            case .failure(let f) where f.session == nil && f.message.hasPrefix("接不上：") && cancel?.stopped != true:
                note = "上次那个 Orca 对话接不上了（\(f.message.dropFirst(4))），新开了一个"
            case .failure(let f): return .failure(f)
            }
        }
        switch await launch(me, message: message, deadline: deadline, cancel: cancel) {
        case .success(var r): r.note = note; return .success(r)
        case .failure(let f): return .failure(f)
        }
    }

    private static func stoppedFail(_ name: String, _ s: String?) -> OrcaFail {
        OrcaFail(message: "已停止等待；Orca 里的「\(name)」可能还在做，可以到 Orca 里打开这个对话看", session: s)
    }
    private static func timeoutFail(_ name: String, _ s: String, _ t: TimeInterval) -> OrcaFail {
        OrcaFail(message: "「\(name)」超过 \(max(1, Int(t / 60))) 分钟没回完（可能还在做，或在等人确认）：到 Orca 里打开这个对话看", session: s)
    }

    /// 接着原对话：send 拿请求号 → wait 直到这轮结束（退出码 0）→ read 取回复
    private static func continueChat(_ s: String, message: String, deadline: Date, cancel: BuildCancel?, name: String) async -> Result<Reply, OrcaFail> {
        let total = deadline.timeIntervalSinceNow
        let so = await run(["agent", "send", "orca_session_id:" + s, message, "--json"], timeout: 30, cancel: cancel)
        if so.stopped { return .failure(stoppedFail(name, nil)) }
        guard let sr = result(so), let rid = parseSend(sr) else { return .failure(OrcaFail(message: "接不上：" + why(so))) }
        var ended = false
        while !ended {
            let left = deadline.timeIntervalSinceNow
            guard left > 1 else { return .failure(timeoutFail(name, s, total)) }
            let w = await run(["agent", "wait", rid, "--timeout", "\(Int(min(120, max(5, left))))", "--json"], timeout: min(120, max(5, left)) + 30, cancel: cancel)
            if w.stopped { return .failure(stoppedFail(name, s)) }
            if w.code == 0 { ended = true; break }
            if w.code == 2 || w.timedOut { continue }
            let st = (w.json?["result"] as? [String: Any])?["status"] as? String ?? ""
            if st == "fenced" { return .failure(OrcaFail(message: "接不上：那个对话已经被换掉了")) }
            if st == "refused" { return .failure(OrcaFail(message: "「\(name)」拒绝了这条消息：" + why(w), session: s)) }
            // shared / unproven：分不清是哪一轮，改看对话状态
            switch await pollDone(s, sent: message, deadline: deadline, cancel: cancel, name: name, seen: true) {
            case .success(let r): return .success(r)
            case .failure(let f): return .failure(f)
            }
        }
        return await readReply(s, sent: message, name: name, waiting: false, cancel: cancel)
    }

    /// 新开对话：找它的主工作区 → launch → 看状态直到做完 → read 取回复
    private static func launch(_ me: ExtCandidate, message: String, deadline: Date, cancel: BuildCancel?) async -> Result<Reply, OrcaFail> {
        var home: String? = nil
        let po = await run(["worktree", "ps", "--json"], timeout: 30, cancel: cancel)
        if po.stopped { return .failure(stoppedFail(me.name, nil)) }
        if let pr = result(po) { home = parseHome(ps: pr, bot: me.name) }
        if home == nil {
            let ao = await run(["agent", "list", "--json"], timeout: 30, cancel: cancel)
            if let ar = result(ao) { home = parseHome(agents: ar, bot: me.name) }
            else if result(po) == nil { return .failure(OrcaFail(message: why(po))) }
        }
        guard let wid = home else { return .failure(OrcaFail(message: "在 Orca 里找不到「\(me.name)」的工作区，没法给它开对话")) }
        let lo = await run(["agent", "launch", "--agent", me.agent ?? "kiro", "--worktree", wid, "--surface", "chat", "--prompt", message, "--json"], timeout: 90, cancel: cancel)
        if lo.stopped { return .failure(stoppedFail(me.name, nil)) }
        guard let lr = result(lo) else { return .failure(OrcaFail(message: "给「\(me.name)」开对话没成功：" + why(lo))) }
        guard let sid = parseLaunch(lr) else {
            let kind = ((lr["outcome"] as? [String: Any])?["kind"] as? String) ?? ""
            return .failure(OrcaFail(message: kind == "terminal" ? "Orca 把「\(me.name)」开成了终端，读不回它的回复：在 Orca 里把它的 agent 设成 Chat 再试" : "Orca 开了对话但没给对话编号"))
        }
        return await pollDone(sid, sent: message, deadline: deadline, cancel: cancel, name: me.name, seen: false)
    }

    /// 看对话状态：done = 回完；blocked / waiting = 在等人（把它最后说的话交回，写明在等主人）
    private static func pollDone(_ s: String, sent: String, deadline: Date, cancel: BuildCancel?, name: String, seen: Bool) async -> Result<Reply, OrcaFail> {
        let t0 = Date()
        let total = deadline.timeIntervalSince(t0)
        var seenWorking = seen
        while Date() < deadline {
            if cancel?.stopped == true { return .failure(stoppedFail(name, s)) }
            let o = await run(["agent", "show", "orca_session_id:" + s, "--json"], timeout: 30, cancel: cancel)
            if o.stopped { return .failure(stoppedFail(name, s)) }
            let st = result(o).flatMap(parseState) ?? ""
            if st == "working" { seenWorking = true }
            let settled = seenWorking || Date().timeIntervalSince(t0) >= OrcaRun.settle
            if settled, ["done", "blocked", "waiting"].contains(st) {
                let r = await readReply(s, sent: sent, name: name, waiting: st != "done", cancel: cancel)
                // done 了但还读不到回复：多半是状态还没刷新，再等等
                if case .failure(let f) = r, f.message.hasPrefix("没读到"), Date().timeIntervalSince(t0) < 60 || seenWorking == false {
                    try? await Task.sleep(nanoseconds: UInt64(OrcaRun.pollEvery * 1e9)); continue
                }
                return r
            }
            try? await Task.sleep(nanoseconds: UInt64(OrcaRun.pollEvery * 1e9))
        }
        return .failure(timeoutFail(name, s, total))
    }

    private static func readReply(_ s: String, sent: String, name: String, waiting: Bool, cancel: BuildCancel?) async -> Result<Reply, OrcaFail> {
        let o = await run(["agent", "read", "orca_session_id:" + s, "--limit", "20", "--json"], timeout: 30, cancel: cancel)
        if o.stopped { return .failure(stoppedFail(name, s)) }
        guard let r = result(o) else { return .failure(OrcaFail(message: "读不回「\(name)」的回复：" + why(o), session: s)) }
        guard var t = lastReply(r, sent: sent) else { return .failure(OrcaFail(message: "没读到「\(name)」的回复", session: s)) }
        if t == "NO_REPLY" { t = "（它这次没有回复文字）" }
        if waiting { t += "\n\n（「\(name)」在 Orca 里等主人回答或确认）" }
        return .success(Reply(text: t, session: s, waiting: waiting))
    }
}

// MARK: - Build 智能体：名单

enum BuildExt {
    static func candidates() async -> Result<[ExtCandidate], OrcaFail> {
        guard BuildRuntime.exe != nil else { return .failure(OrcaFail(message: "本机没装 linky 命令行，没法列出 Build 智能体")) }
        guard BuildRuntime.on else { return .failure(OrcaFail(message: "设置 → 外部工具里关掉了「灵基 Build」，先打开它")) }
        switch await BuildRuntime.options() {
        case .failure(let f): return .failure(OrcaFail(message: f.message))
        case .success(let o):
            if o.agents.isEmpty { return .failure(OrcaFail(message: o.agentProblem ?? "Build 没有可用的智能体")) }
            return .success(o.agents.map { ExtCandidate(source: .build, ref: $0.id, name: $0.name, desc: $0.desc, note: $0.installed ? nil : "本机 Build 还没装这个智能体") })
        }
    }

    /// 交给 Build 智能体时的补充上下文（主人在 Build 里看不到）
    static func context(_ b: ExtBot, prev: ExtConv?) -> String {
        var s = "这条消息是主人桌宠「\(appName)」里的\(bossName)转交给你的，你的回复会交回给\(bossName)再转述给主人。按你自己的规矩和权限做事；要主人确认的，在回复里写清楚问题和选项。"
        if let p = prev, !p.turns.isEmpty { s += "\n\n（接着之前的事。之前几轮：）\n" + ExtMemory.recap(p) }
        return s
    }
}
