import AppKit
import Foundation
import UserNotifications

// MARK: - 一键动作：动作卡（每个动作一个小文件）、后台执行、执行记录、AI 找可固化的流程
// 后台执行用设置里选的默认 AI（见 Runtimes.swift：AIPrefs / AIRunner）。工具名单用 Kiro 的工具名，各家换成自己的权限参数：
// Kiro：kiro-cli chat --no-interactive --v2 --trust-tools=<这个动作允许的工具> --output-format stream-json <提示词>
// 为什么加 --v2：本机默认引擎 v3 不看 --trust-tools（放开读文件也照样能跑任何命令），v2 才会真的按名单拦。

/// 动作卡里的一个参数：点按钮时填，或者自动取
struct ActionParam: Codable, Identifiable, Hashable {
    var key: String
    var label: String
    /// text 手填；clipboard 自动取剪贴板（可改）；folder 选目录；choice 从 options 里选
    var kind: String = "text"
    var defaultValue: String? = nil
    var options: [String]? = nil
    var required: Bool? = nil
    /// 多个值（逗号分隔）：记忆时拆成单个值分别记，表单里可多选
    var multi: Bool? = nil
    var id: String { key }
    enum CodingKeys: String, CodingKey { case key, label, kind, options, required, multi; case defaultValue = "default" }
    init(key: String, label: String, kind: String = "text", defaultValue: String? = nil, options: [String]? = nil, required: Bool? = nil) {
        self.key = key; self.label = label; self.kind = kind; self.defaultValue = defaultValue; self.options = options; self.required = required
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        label = (try? c.decode(String.self, forKey: .label)) ?? key
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "text"
        defaultValue = try? c.decode(String.self, forKey: .defaultValue)
        options = try? c.decode([String].self, forKey: .options)
        required = try? c.decode(Bool.self, forKey: .required)
        multi = try? c.decode(Bool.self, forKey: .multi)
    }
}

struct ActionCard: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    /// 一个表情，或者 SF Symbol 名
    var icon: String = "⚡️"
    /// 提示词模板，用 {{参数名}} 引用参数；可以写成「用某某技能做……」
    var prompt: String = ""
    var params: [ActionParam] = []
    /// 在哪个目录执行；空 = 家目录；可以写 {{参数名}}（配合「选目录」参数）
    var cwd: String = ""
    /// 允许 AI 用的工具（kiro v2 的工具名：fs_read、grep、glob、fs_write、execute_bash、web_search、web_fetch）
    var tools: [String] = ["fs_read", "grep", "glob"]
    /// 会不会对外写东西（推送、提缺陷、发消息、改状态）：会 → 执行前必须先确认
    var writes: Bool = false
    /// 对外写了什么，确认时显示
    var writesNote: String = ""
    /// ai = 交给 AI；script = 步骤每次一样，直接跑脚本（参数以环境变量 P_参数名 传入）
    var mode: String = "ai"
    var script: String = ""
    var createdAt: String = ""
    /// 从哪来：candidate = AI 找出来的，manual = 手写
    var source: String = "manual"
    /// 新建时主人说的那句话（「帮我执行 ~/bin/deploy.sh」），编辑时可以改了重新生成
    var ask: String = ""

    enum CodingKeys: String, CodingKey { case id, name, icon, prompt, params, cwd, tools, writes, writesNote, mode, script, createdAt, source, ask }
    init(id: String, name: String) { self.id = id; self.name = name }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = (try? c.decode(String.self, forKey: .icon)) ?? "⚡️"
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
        params = (try? c.decode([ActionParam].self, forKey: .params)) ?? []
        cwd = (try? c.decode(String.self, forKey: .cwd)) ?? ""
        tools = (try? c.decode([String].self, forKey: .tools)) ?? ["fs_read", "grep", "glob"]
        writes = (try? c.decode(Bool.self, forKey: .writes)) ?? false
        writesNote = (try? c.decode(String.self, forKey: .writesNote)) ?? ""
        mode = (try? c.decode(String.self, forKey: .mode)) ?? "ai"
        script = (try? c.decode(String.self, forKey: .script)) ?? ""
        createdAt = (try? c.decode(String.self, forKey: .createdAt)) ?? ""
        source = (try? c.decode(String.self, forKey: .source)) ?? "manual"
        ask = (try? c.decode(String.self, forKey: .ask)) ?? ""
    }
    var isScript: Bool { mode == "script" }
}

/// 一次执行的记录
struct ActionRun: Codable, Identifiable, Hashable {
    var id: String
    var cardId: String
    var cardName: String
    var icon: String
    var startedAt: Date
    var endedAt: Date? = nil
    /// running / ok / failed / needsReply（AI 做完了但最后在问我）
    var status: String = "running"
    var summary: String = ""
    var fullText: String = ""
    var sessionId: String? = nil
    var cwd: String = ""
    var values: [String: String] = [:]
    var mode: String = "ai"
    /// 主人点了「完成」：面板上不再显示，但记录留在历史文件里（找可固化流程时要看失败率和追问次数）
    var done: Bool? = nil
    /// 填好参数后发给 Kiro 的提示词（不含后台说明）
    var prompt: String? = nil
    /// 做完之后主人追问了几次
    var followUps: Int? = nil
    /// 应用自己存的对话（Kiro 自己的记录读不到时兜底显示）
    var turns: [ActionTurn]? = nil
    /// 这次用的哪个 AI（AIRuntime 的值）；nil = 老记录，都是 Kiro
    var ai: String? = nil
    var isRunning: Bool { status == "running" }
    var failed: Bool { status == "failed" }
    var isDone: Bool { done == true }
    var runtime: AIRuntime { AIRuntime(rawValue: ai ?? "") ?? .kiro }
    /// Kiro 靠对话编号接着聊；别的 AI 把前面的对话带上重问，有内容就能追问
    var hasChat: Bool {
        guard mode != "script" else { return false }
        if runtime == .kiro { return (sessionId ?? "").isEmpty == false }
        return !(turns ?? []).filter { $0.role == "assistant" }.isEmpty
    }
}

struct ActionTurn: Codable, Hashable {
    var role: String   // user / assistant
    var text: String
    var at: Date
}

/// AI 找出来的候选
struct ActionCandidate: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var what: String = ""
    var count: Int = 0
    var examples: [String] = []
    var prompt: String = ""
    var params: [ActionParam] = []
    /// ai / script
    var mode: String = "ai"
    var why: String = ""
    var writes: Bool = true
    var writesNote: String = ""
    var tools: [String] = ["fs_read", "grep", "glob"]
    var script: String = ""
    var icon: String = "⚡️"
    /// 从历史原话里提取出的参数初始值：参数名 → 值（越常用越靠前）
    var values: [String: [String]] = [:]
    /// 这件事出现在哪几段对话里（Kiro 对话编号）：固化时从这些对话里取 AI 实际跑过的命令做依据
    var sessions: [String] = []
    enum CodingKeys: String, CodingKey { case id, title, what, count, examples, prompt, params, mode, why, writes, writesNote, tools, script, icon, values, sessions }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = try c.decode(String.self, forKey: .title)
        id = (try? c.decode(String.self, forKey: .id)) ?? title
        what = (try? c.decode(String.self, forKey: .what)) ?? ""
        count = (try? c.decode(Int.self, forKey: .count)) ?? 0
        examples = (try? c.decode([String].self, forKey: .examples)) ?? []
        prompt = (try? c.decode(String.self, forKey: .prompt)) ?? ""
        params = (try? c.decode([ActionParam].self, forKey: .params)) ?? []
        mode = (try? c.decode(String.self, forKey: .mode)) ?? "ai"
        why = (try? c.decode(String.self, forKey: .why)) ?? ""
        writes = (try? c.decode(Bool.self, forKey: .writes)) ?? true   // AI 没说清就当作会写，更保险
        writesNote = (try? c.decode(String.self, forKey: .writesNote)) ?? ""
        tools = (try? c.decode([String].self, forKey: .tools)) ?? ["fs_read", "grep", "glob"]
        script = (try? c.decode(String.self, forKey: .script)) ?? ""
        icon = (try? c.decode(String.self, forKey: .icon)) ?? "⚡️"
        values = (try? c.decode([String: [String]].self, forKey: .values)) ?? [:]
        sessions = (try? c.decode([String].self, forKey: .sessions)) ?? []
    }
}

/// AI 看了执行记录后给的改进建议
struct ActionImprovement: Codable, Identifiable, Hashable {
    var cardId: String
    var reason: String
    var newPrompt: String
    var id: String { cardId + "|" + String(newPrompt.hashValue) }
}

struct DiscoverResult: Codable {
    var at: Date
    var candidates: [ActionCandidate]
    var improvements: [ActionImprovement]
    var paramSuggestions: [ParamSuggestion]? = nil
}

// MARK: - 命令行：一次执行，边跑边读输出，超时就停

enum ActionProc {
    struct Out { var code: Int32; var out: Data; var err: Data; var timedOut: Bool; var cancelled: Bool }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var o = Data(), e = Data(), timedOut = false, cancelled = false
    }

    static func kiroPath() -> String? { AIRuntime.kiro.resolve()?.exe }

    /// 子进程的环境：PATH 用统一的查找目录（常见目录 + 登录 shell 的 PATH）
    static func env(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ToolFinder.pathValue()
        env["NO_COLOR"] = "1"
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// 跑某个命令时用：把它自己所在的目录（node 脚本旁边就是 node）放在 PATH 最前
    static func env(forExe exe: String, _ extra: [String: String] = [:]) -> [String: String] {
        var e = env(extra)
        let dirs = [(exe as NSString).deletingLastPathComponent, (ToolFinder.realPath(exe) as NSString).deletingLastPathComponent]
        e["PATH"] = ToolFinder.pathValue(first: dirs)
        return e
    }

    /// register：把进程交出去，方便「停止」
    static func run(_ exe: String, _ args: [String], cwd: String, env: [String: String], timeout: TimeInterval, register: @escaping @Sendable (Process) -> Void = { _ in }) async -> Out {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            var isDir: ObjCBool = false
            let dir = FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir) && isDir.boolValue ? cwd : NSHomeDirectory()
            p.currentDirectoryURL = URL(fileURLWithPath: dir)
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            let b = Box()
            out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; b.lock.lock(); b.o.append(d); b.lock.unlock() }
            err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; b.lock.lock(); b.e.append(d); b.lock.unlock() }
            let killer = DispatchWorkItem { b.lock.lock(); b.timedOut = true; b.lock.unlock(); p.terminate() }
            p.terminationHandler = { pr in
                killer.cancel()
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                let ro = out.fileHandleForReading.readDataToEndOfFile(), re = err.fileHandleForReading.readDataToEndOfFile()
                b.lock.lock(); b.o.append(ro); b.e.append(re)
                let r = Out(code: pr.terminationStatus, out: b.o, err: b.e, timedOut: b.timedOut, cancelled: b.cancelled)
                b.lock.unlock()
                cont.resume(returning: r)
            }
            do {
                try p.run()
                register(p)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            } catch {
                cont.resume(returning: Out(code: -1, out: Data(), err: Data("启动失败：\(error.localizedDescription)".utf8), timedOut: false, cancelled: false))
            }
        }
    }

    /// 解析 kiro 的 stream-json 输出
    struct Parsed { var sessionId: String?; var status: String; var text: String; var error: String? }
    static func parse(_ data: Data) -> Parsed {
        var sid: String?, final: String?, status = "", err: String?, chunks = ""
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard line.first == "{", let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let t = o["type"] as? String, let d = o["data"] as? [String: Any] else { continue }
            if let s = d["sessionId"] as? String, !s.isEmpty { sid = s }
            switch t {
            case "runFinished":
                status = (d["status"] as? String) ?? ""
                if d["finalTextTruncated"] as? Bool != true { final = d["finalText"] as? String }
            case "runError":
                err = d["message"] as? String
            case "sessionUpdate":
                if let u = d["update"] as? [String: Any], (u["sessionUpdate"] as? String) == "agent_message_chunk",
                   let c = u["content"] as? [String: Any], let tx = c["text"] as? String { chunks += tx }
            default: break
            }
        }
        return Parsed(sessionId: sid, status: status, text: (final ?? chunks).trimmingCharacters(in: .whitespacesAndNewlines), error: err)
    }
}

// MARK: - 存储与执行

@MainActor
final class ActionStore: ObservableObject {
    static let shared = ActionStore()

    @Published var cards: [ActionCard] = []
    @Published var runs: [ActionRun] = []
    @Published var discovering = false
    @Published var discoverStart: Date? = nil
    @Published var discoverError: String? = nil
    @Published var candidates: [ActionCandidate] = []
    @Published var improvements: [ActionImprovement] = []
    @Published var paramSuggestions: [ParamSuggestion] = []
    /// 参数记忆变了就加 1，让表单刷新
    @Published var memoryTick = 0
    var memCache: [String: ParamMemory] = [:]
    @Published var lastDiscover: Date? = nil
    /// 调试：置为 true 时不弹系统通知
    var quiet = false
    /// 正在回答追问的执行（执行编号）；pending 是主人刚发出、还没落到 Kiro 记录里的那句话
    @Published var chatBusy: Set<String> = []
    @Published var chatPending: [String: String] = [:]
    @Published var chatError: [String: String] = [:]
    /// 点「继续追问」时由应用接上：打开客户端窗口里的追问页
    var onOpenChat: (String) -> Void = { _ in }

    private var procs: [String: Process] = [:]
    private var discoverProc: Process?
    private var ignored: [String] = []

    var dir: String { (Paths.home as NSString).appendingPathComponent("actions") }
    var stateDir: String { (dir as NSString).appendingPathComponent(".state") }
    private var historyFile: String { (stateDir as NSString).appendingPathComponent("history.json") }
    private var ignoredFile: String { (stateDir as NSString).appendingPathComponent("ignored.json") }
    private var candFile: String { (stateDir as NSString).appendingPathComponent("candidates.json") }

    var runningCount: Int { runs.filter { $0.isRunning }.count + (discovering ? 1 : 0) }
    /// 这个动作最新的一次执行；主人点了「完成」就不再显示
    func latest(_ c: ActionCard) -> ActionRun? {
        guard let r = runs.first(where: { $0.cardId == c.id }), !r.isDone else { return nil }
        return r
    }
    /// 还没点「完成」、能追问的执行
    var openChats: [ActionRun] { runs.filter { !$0.isDone && !$0.isRunning && $0.hasChat } }
    func run(byId id: String) -> ActionRun? { runs.first { $0.id == id } }

    func markDone(_ rid: String) {
        guard let i = runs.firstIndex(where: { $0.id == rid }), !runs[i].isRunning else { return }
        runs[i].done = true; saveHistory()
    }
    func openChat(_ rid: String) { onOpenChat(rid) }

    init() {
        try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
        reload()
        loadState()
    }

    // MARK: 动作卡

    func reload() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".json") }.sorted()
        var out: [ActionCard] = []
        for f in files {
            if let d = fm.contents(atPath: (dir as NSString).appendingPathComponent(f)),
               let c = try? JSONDecoder().decode(ActionCard.self, from: d) { out.append(c) }
        }
        cards = out
    }

    func save(_ c: ActionCard) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let d = try? enc.encode(c) { try? d.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(c.id + ".json"))) }
        reload()
    }

    func delete(_ c: ActionCard) {
        try? FileManager.default.removeItem(atPath: (dir as NSString).appendingPathComponent(c.id + ".json"))
        reload()
    }

    func uniqueId(_ base: String) -> String {
        let slug = base.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        let b = slug.isEmpty ? "action" : String(slug.prefix(40))
        var id = b, n = 2
        while cards.contains(where: { $0.id == id }) { id = "\(b)-\(n)"; n += 1 }
        return id
    }

    /// 固化：候选 → 动作卡（名称、提示词可改）
    @discardableResult
    /// mode：主人在表单上选的方式（nil = 按候选原来的）；alt：另一种方式下的内容，切回去时用
    /// params / cwd：脚本方式下自动写出的脚本带的参数和执行目录（nil = 用候选原来的）
    func solidify(_ cand: ActionCandidate, name: String, text: String, writes: Bool, mode: String? = nil, alt: String? = nil,
                  params: [ActionParam]? = nil, cwd: String? = nil) -> ActionCard {
        var c = ActionCard(id: uniqueId(cand.id.isEmpty ? name : cand.id), name: name)
        c.icon = cand.icon
        c.params = params ?? cand.params
        if let w = cwd, !w.isEmpty { c.cwd = w }
        c.tools = cand.tools
        c.writes = writes
        c.writesNote = cand.writesNote
        c.mode = mode ?? (cand.mode == "script" && !cand.script.isEmpty ? "script" : "ai")
        if c.isScript { c.script = text; c.prompt = alt ?? cand.prompt } else { c.prompt = text; c.script = alt ?? cand.script }
        c.source = "candidate"
        c.createdAt = nowString()
        if c.isScript { c.tools = [] } else if c.tools.isEmpty { c.tools = ["fs_read", "grep", "glob"] }
        save(c)
        seed(c, cand.values)   // 历史原话里提取出的参数值，一开始就有选项可点
        candidates.removeAll { $0.id == cand.id }
        saveCandidates()
        return c
    }

    func ignore(_ cand: ActionCandidate) {
        ignored.append(cand.title)
        try? JSONEncoder().encode(ignored).write(to: URL(fileURLWithPath: ignoredFile))
        candidates.removeAll { $0.id == cand.id }
        saveCandidates()
    }

    func applyImprovement(_ imp: ActionImprovement) {
        if var c = cards.first(where: { $0.id == imp.cardId }) { c.prompt = imp.newPrompt; save(c) }
        improvements.removeAll { $0.id == imp.id }
        saveCandidates()
    }

    func dismissImprovement(_ imp: ActionImprovement) { improvements.removeAll { $0.id == imp.id }; saveCandidates() }

    // MARK: 执行记录

    private func loadState() {
        if let d = FileManager.default.contents(atPath: historyFile), let r = try? iso.decode([ActionRun].self, from: d) {
            runs = r.map { x in
                // 应用重启时还在「执行中」的，其实已经断了
                var x = x
                if x.isRunning { x.status = "failed"; x.summary = "应用重启，这次执行被中断"; x.endedAt = Date() }
                return x
            }
        }
        if let d = FileManager.default.contents(atPath: ignoredFile), let r = try? JSONDecoder().decode([String].self, from: d) { ignored = r }
        if let d = FileManager.default.contents(atPath: candFile), let r = try? iso.decode(DiscoverResult.self, from: d) {
            candidates = r.candidates.filter { !ignored.contains($0.title) }
            improvements = r.improvements
            paramSuggestions = r.paramSuggestions ?? []
            lastDiscover = r.at
        }
    }

    private let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    func saveHistory() {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        // 最近 30 次，加上所有还没点「完成」的（它们要一直显示）
        var keep: [ActionRun] = []
        for (i, r) in runs.enumerated() where i < 30 || !r.isDone { keep.append(r) }
        try? e.encode(keep).write(to: URL(fileURLWithPath: historyFile))
    }
    func saveCandidates() {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try? e.encode(DiscoverResult(at: lastDiscover ?? Date(), candidates: candidates, improvements: improvements, paramSuggestions: paramSuggestions)).write(to: URL(fileURLWithPath: candFile))
    }

    /// 最近几次里出问题的比例，提示改提示词
    func trouble(_ c: ActionCard) -> String? {
        let rs = runs.filter { $0.cardId == c.id && !$0.isRunning }.prefix(5)
        guard rs.count >= 3 else { return nil }
        let bad = rs.filter { $0.failed || $0.status == "needsReply" }.count
        return bad * 2 >= rs.count ? "最近 \(rs.count) 次有 \(bad) 次失败或要追问，可能该改提示词" : nil
    }

    // MARK: 拼提示词

    static func fill(_ t: String, _ v: [String: String]) -> String {
        var s = t
        for (k, x) in v { s = s.replacingOccurrences(of: "{{\(k)}}", with: x) }
        return s
    }

    func resolvedCwd(_ c: ActionCard, _ v: [String: String]) -> String {
        let s = Self.fill(c.cwd, v).trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return NSHomeDirectory() }
        return (s as NSString).expandingTildeInPath
    }

    static let wrapper = "【桌宠后台一键动作】这是后台自动执行，旁边没人回答问题：不要运行 worktrack，不要登记对话跟进。能自己判断的直接做完；确实缺信息，才在最后一句话问清楚。做完后用不超过 5 句中文汇报结果，不要贴大段输出。\n\n"

    /// 「将要做什么」：确认页和记录里都用这份
    func preview(_ c: ActionCard, _ v: [String: String]) -> String {
        c.isScript ? Self.fill(c.script, v) : Self.fill(c.prompt, v)
    }

    func kiroArgs(tools: [String], prompt: String, resume: String? = nil) -> [String] {
        var a = ["chat", "--no-interactive", "--v2", "--trust-tools=" + tools.joined(separator: ","), "--output-format", "stream-json"]
        if let r = resume { a += ["--resume-id", r] }
        a.append(prompt)
        return a
    }

    // MARK: 执行

    @discardableResult
    func run(_ c: ActionCard, values: [String: String]) -> String {
        var r = ActionRun(id: UUID().uuidString, cardId: c.id, cardName: c.name, icon: c.icon, startedAt: Date())
        r.cwd = resolvedCwd(c, values); r.values = values; r.mode = c.mode
        if !c.isScript { r.prompt = Self.fill(c.prompt, values) }
        recordParams(c, values)
        // 同一个动作再跑一次：新的取代旧的显示，旧的记为完成（历史里照样留着）
        for i in runs.indices where runs[i].cardId == c.id && !runs[i].isRunning { runs[i].done = true }
        runs.insert(r, at: 0); saveHistory()
        let rid = r.id
        Task { await self.exec(c, values, rid) }
        return rid
    }

    private func exec(_ c: ActionCard, _ v: [String: String], _ rid: String) async {
        let cwd = resolvedCwd(c, v)
        let box = ProcBox(self, rid)
        if c.isScript {
            var extra: [String: String] = [:]
            for (k, x) in v { extra["P_" + k] = x }
            let o = await ActionProc.run("/bin/zsh", ["-c", c.script], cwd: cwd, env: ActionProc.env(extra), timeout: 600, register: box.register)
            let text = ActionProc.clean(o.out).trimmingCharacters(in: .whitespacesAndNewlines)
            let errText = ActionProc.clean(o.err).trimmingCharacters(in: .whitespacesAndNewlines)
            if o.timedOut { finish(rid, "failed", "超过 10 分钟没跑完，已停止", text, nil) }
            else if o.cancelled || procWasStopped(rid) { finish(rid, "failed", "已手动停止", text, nil) }
            else if o.code != 0 { finish(rid, "failed", "脚本退出码 \(o.code)：" + String((errText.isEmpty ? text : errText).suffix(160)), text + "\n" + errText, nil) }
            else { finish(rid, "ok", String((text.isEmpty ? "脚本跑完了，没有输出" : text).prefix(200)), text, nil) }
            return
        }
        guard let rt = AIPrefs.current() else { finish(rid, "failed", AIPrefs.noneMsg, "", nil); return }
        if let i = runs.firstIndex(where: { $0.id == rid }) { runs[i].ai = rt.rawValue }
        let prompt = Self.wrapper + Self.fill(c.prompt, v)
        let o = await AIRunner.run(rt, prompt, tools: c.tools, cwd: cwd, timeout: 900, register: box.register)
        if o.timedOut { finish(rid, "failed", "超过 15 分钟没跑完，已停止", o.text, o.sessionId) }
        else if procWasStopped(rid) { finish(rid, "failed", "已手动停止", o.text, o.sessionId) }
        else if let e = o.error { finish(rid, "failed", e, o.text, o.sessionId) }
        else if o.status != "success" && o.text.isEmpty {
            finish(rid, "failed", "没跑成功" + (o.errTail.isEmpty ? "" : "：" + o.errTail), o.text, o.sessionId)
        } else {
            let last = o.text.split(separator: "\n").last.map(String.init) ?? ""
            let asks = last.hasSuffix("?") || last.hasSuffix("？")
            finish(rid, asks ? "needsReply" : "ok", String(o.text.prefix(200)), o.text, o.sessionId)
        }
    }

    private var stopped: Set<String> = []
    private func procWasStopped(_ rid: String) -> Bool { stopped.contains(rid) }

    func stop(_ rid: String) {
        stopped.insert(rid)
        procs[rid]?.terminate()
    }

    fileprivate func attach(_ rid: String, _ p: Process) { procs[rid] = p }

    private func finish(_ rid: String, _ status: String, _ summary: String, _ full: String, _ sid: String?) {
        guard let i = runs.firstIndex(where: { $0.id == rid }) else { return }
        runs[i].status = status; runs[i].summary = summary; runs[i].fullText = full
        runs[i].endedAt = Date(); runs[i].sessionId = sid
        if runs[i].mode != "script" {
            runs[i].turns = [ActionTurn(role: "user", text: runs[i].prompt ?? "", at: runs[i].startedAt)]
            if !full.isEmpty { runs[i].turns?.append(ActionTurn(role: "assistant", text: full, at: Date())) }
        }
        procs[rid] = nil; stopped.remove(rid)
        saveHistory()
        let r = runs[i]
        let title = (status == "ok" ? "✅ " : status == "needsReply" ? "💬 " : "⚠️ ") + r.cardName + (status == "ok" ? " 做完了" : status == "needsReply" ? " 想问你一句" : " 没成功")
        notify(title, summary)
    }

    func notify(_ title: String, _ body: String) {
        guard !quiet else { return }
        guard Bundle.main.bundleIdentifier != nil else { Self.osaNotify(title, body); return }   // 不是打包的 App（调试运行）时没法用系统通知框架
        let n = UNUserNotificationCenter.current()
        n.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            if ok {
                let c = UNMutableNotificationContent(); c.title = title; c.body = String(body.prefix(140)); c.sound = .default
                n.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            } else {
                // 没授权通知时退回系统脚本通知
                Self.osaNotify(title, body)
            }
        }
    }

    nonisolated static func osaNotify(_ title: String, _ body: String) {
        let esc: (String) -> String = { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "display notification \"\(esc(String(body.prefix(140))))\" with title \"\(esc(title))\""]
        try? p.run()
    }

    // MARK: 继续追问（在应用里，不再开终端）

    static let followWrapper = "【桌宠追问】这是后台回答，不要运行 worktrack，不要登记对话跟进。\n\n"

    /// 接着这次对话问：Kiro 用 --resume-id <编号> 接上（工具只放开这个动作允许的）；
    /// 别的 AI 没有统一的接续方式，就把应用自己存的前面几轮一起带上重问一次
    func followUp(_ rid: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !chatBusy.contains(rid), let r = run(byId: rid), r.hasChat else { return }
        let rt = r.runtime
        guard rt.installed else { chatError[rid] = rt.switchedOff ? "这次是用 \(rt.label) 跑的，" + ToolSwitch.offMsg(rt.label) : "本机没找到 \(rt.cli)（这次是用 \(rt.label) 跑的），可以到「设置 → 外部工具」安装"; return }
        let tools = cards.first(where: { $0.id == r.cardId })?.tools ?? ["fs_read", "grep", "glob"]
        chatBusy.insert(rid); chatPending[rid] = t; chatError[rid] = nil
        let prompt = rt == .kiro ? Self.followWrapper + t : Self.followWrapper + AIRunner.replayPrompt(r.turns ?? [], t)
        let resume = rt == .kiro ? r.sessionId : nil
        Task {
            let o = await AIRunner.run(rt, prompt, tools: tools, cwd: r.cwd, timeout: 900, resume: resume)
            self.chatBusy.remove(rid); self.chatPending[rid] = nil
            guard let i = self.runs.firstIndex(where: { $0.id == rid }) else { return }
            if o.timedOut { self.chatError[rid] = "超过 15 分钟没回答完，已停止"; return }
            if let e = o.problem { self.chatError[rid] = e; return }
            var turns = self.runs[i].turns ?? []
            turns.append(ActionTurn(role: "user", text: t, at: Date()))
            turns.append(ActionTurn(role: "assistant", text: o.text, at: Date()))
            self.runs[i].turns = turns
            self.runs[i].followUps = (self.runs[i].followUps ?? 0) + 1
            self.runs[i].fullText = o.text
            self.runs[i].summary = String(o.text.prefix(200))
            let last = o.text.split(separator: "\n").last.map(String.init) ?? ""
            self.runs[i].status = last.hasSuffix("?") || last.hasSuffix("？") ? "needsReply" : "ok"
            self.runs[i].endedAt = Date()
            self.saveHistory()
            self.notify("💬 " + self.runs[i].cardName + " 回答了", String(o.text.prefix(140)))
        }
    }

    // MARK: 找可固化的流程（只在手动点按钮时运行）

    func discover() {
        guard !discovering else { return }
        discovering = true; discoverStart = Date(); discoverError = nil
        Task { await self.doDiscover() }
    }

    func stopDiscover() { discoverProc?.terminate() }

    private func doDiscover() async {
        let digest = (stateDir as NSString).appendingPathComponent("digest.md")
        // 1) 整理素材：只读 ~/.kiro/sessions 和 data.json
        let py = (Paths.home as NSString).appendingPathComponent("bin/actions_digest.py")
        let d = await ActionProc.run("/usr/bin/python3", [py, "--out", digest, "--data", Paths.data, "--actions-dir", dir, "--max-sessions", "600"],
                                     cwd: stateDir, env: ActionProc.env(), timeout: 120)
        if d.code != 0 {
            endDiscover(error: "整理历史对话失败：" + String(decoding: d.err, as: UTF8.self).suffix(200)); return
        }
        guard let rt = AIPrefs.current() else { endDiscover(error: AIPrefs.noneMsg); return }
        let prompt = Self.wrapper + Self.discoverPrompt(digest: digest)
        let box = ProcBox(self, "discover")
        // 2) 让默认 AI 只读地分析：只放开读文件和搜索
        let p = await AIRunner.run(rt, prompt, tools: ["fs_read", "grep", "glob"], cwd: stateDir, timeout: 900, register: box.register)
        if p.timedOut { endDiscover(error: "超过 15 分钟没分析完，已停止"); return }
        if let e = p.problem { endDiscover(error: e); return }
        guard let res = Self.parseDiscover(p.text) else {
            endDiscover(error: "结果不是预期的格式，开头是：" + String(p.text.prefix(120))); return
        }
        candidates = res.candidates.filter { cand in !ignored.contains(cand.title) && !cards.contains(where: { $0.name == cand.title }) }
        improvements = res.improvements.filter { i in cards.contains { $0.id == i.cardId } }
        paramSuggestions = (res.paramSuggestions ?? []).compactMap { validSuggestion($0) }
        lastDiscover = Date()
        saveCandidates()
        endDiscover(error: nil)
        notify("🔎 找完了", candidates.isEmpty && improvements.isEmpty && paramSuggestions.isEmpty ? "这次没找到值得固化的流程" : "\(candidates.count) 个候选动作，\(improvements.count + paramSuggestions.count) 条改进建议")
    }

    private func endDiscover(error: String?) {
        discovering = false; discoverError = error; discoverProc = nil
        if let e = error { notify("⚠️ 没找成", e) }
    }

    fileprivate func attachDiscover(_ p: Process) { discoverProc = p }

    static func discoverPrompt(digest: String) -> String {
        """
        请读文件 \(digest)，那是我最近发给 AI 的话、对话登记，以及已固化动作的执行记录。只许读文件，不要运行任何命令，不要改任何文件。

        任务一：找出我反复让 AI 做的、步骤基本固定的事（至少出现 2 次，或明显是日常例行的事，如提交代码、写日报、录缺陷）。一次性的探索、排查、讨论不算。已在「主人已忽略」里的不要再推荐；已固化的动作不要重复推荐。
        任务二：看「已固化的动作与最近执行」，如果某个动作经常失败、跑完还在问我，或我事后追问的次数多（素材里写了失败、还在问、追问各几次），给出改进后的完整提示词。没有就返回空数组。
        任务三：看「已固化动作的参数记录」（每个参数填过的值和次数、最近几次整组参数）：
          · 某个参数几乎总填同一个值 → 建议把它设成默认值（kind=default，写 param 和 value，value 必须是记录里真有的值）；
          · 几个参数的值总是一起出现 → 建议合并成常用组合（kind=combo，values 写这几个参数各自的值，至少两个参数）；
          · 已固化动作的原话（在「历史对话」里能找到的，我以前让 AI 做这件事时写的仓库、分支、目录、天数等具体值）里有记录里还没有的值 → 建议补充常用值（kind=seed，seeds 写 参数名→值数组）。
          没有就返回空数组，不要硬凑。
        候选里每个参数也要判断是不是「多个值」：如果原话里常一次填多个（如几个仓库），参数写 "multi":true。并且把原话里出现过的具体值提取出来，写进候选的 values（参数名→值数组，最多 8 个，常用的排前面），这样固化后第一次点开就有选项可点。值要原样照抄原话里的写法，不要编造。

        只输出一个 JSON 对象，不要任何别的文字，也不要代码围栏。格式：
        {"candidates":[{
          "id":"英文短横线名，如 commit-code",
          "title":"动作名称，中文，6 个字内",
          "icon":"一个表情",
          "what":"做的是什么，一句话",
          "count":出现次数（整数）,
          "examples":["最近几次的原话，最多 3 条，每条不超过 80 字"],
          "prompt":"整理好的提示词草稿，每次会变的地方用 {{参数名}} 占位",
          "params":[{"key":"英文参数名","label":"中文说明","kind":"text|clipboard|folder|choice","options":["仅 choice 需要"]}],
          "mode":"script 或 ai",
          "why":"为什么建议这样：步骤每次完全一样 → script；需要读内容、做判断 → ai",
          "script":"mode 为 script 时给 zsh 脚本，参数用环境变量 $P_参数名；否则给空字符串",
          "writes":会不会对外写东西（推送、提缺陷、发消息、改状态；没把握就填 true）,
          "writesNote":"会写什么，一句话；不会写就留空",
          "tools":["这个动作需要的工具，只从 fs_read、grep、glob、web_search、web_fetch、fs_write、execute_bash 里选，够用就好"],
          "values":{"参数名":["从原话里提取的具体值"]},
          "sessions":["这件事出现过的对话编号（素材里每段对话标题行末尾「对话 sess_…」那一串），最多 5 个，最近的排前面"]
        }],
        "improvements":[{"cardId":"已固化动作的 id","reason":"一句话说明为什么","newPrompt":"改进后的完整提示词"}],
        "paramSuggestions":[{"cardId":"动作 id","kind":"default|combo|seed","reason":"一句话原因","param":"仅 default","value":"仅 default","values":{"参数名":"值"},"seeds":{"参数名":["值"]}}]}
        参数的写法里再加上可选的 "multi":true。没有值得固化的就返回 {"candidates":[],"improvements":[],"paramSuggestions":[]}。
        """
    }

    static func parseDiscover(_ text: String) -> DiscoverResult? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return nil }
        struct Raw: Decodable { var candidates: [ActionCandidate]?; var improvements: [ActionImprovement]?; var paramSuggestions: [ParamSuggestion]? }
        guard let d = text[a...b].data(using: .utf8), let r = try? JSONDecoder().decode(Raw.self, from: d) else { return nil }
        return DiscoverResult(at: Date(), candidates: r.candidates ?? [], improvements: r.improvements ?? [], paramSuggestions: r.paramSuggestions ?? [])
    }
}

/// 把进程交给 store 登记，以便「停止」
final class ProcBox: @unchecked Sendable {
    let store: ActionStore, key: String
    init(_ s: ActionStore, _ k: String) { store = s; key = k }
    var register: @Sendable (Process) -> Void {
        { p in
            let s = self.store, k = self.key
            DispatchQueue.main.async { MainActor.assumeIsolated { if k == "discover" { s.attachDiscover(p) } else { s.attach(k, p) } } }
        }
    }
}

extension ActionProc {
    static func clean(_ d: Data) -> String { AI.clean(String(decoding: d, as: UTF8.self)) }
}
