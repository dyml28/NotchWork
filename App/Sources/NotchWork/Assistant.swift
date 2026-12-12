import Foundation
import SwiftUI

// MARK: - 「助手」页签：一条连续对话。总管判断主人这句话归哪个功能，交给对应的小助手；小助手干完交回总管，总管汇报。
// 流程：
//   1. 总管会话（每个底层一个，一直接着用）收到主人的话 → 只回一个 JSON：要哪些小助手干什么 / 直接回答 / 要问主人
//   2. 每个小助手开一个新会话，只拿到自己功能的说明文件和那组命令（bin/notchctl <功能> …），并行跑
//   3. 小助手的结果交回总管会话，总管用中文向主人汇报（这一段边写边显示）
// 授权：底层要跑命令时问我们——小助手跑自己那组命令（没有管道、分号这类拼接）自动允许；worktrack 自动拒绝；其它在聊天里出确认卡。
// 记录存在 <数据目录>/assistant/chat.json，重启后还在；总管会话重启后新开，会把最近几轮对话带给它。

struct AsstCall: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var command: String
    /// pending / in_progress / completed / failed
    var status: String
    var output: String = ""
    /// 授权怎么处理的：自动允许 / 自动拒绝 / 主人允许 / 主人拒绝（没问过就是空）
    var auth: String = ""
}

struct AsstMsg: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case user, boss, helper, perm, error }
    var id = UUID().uuidString
    var role: Role
    var text: String = ""
    var at = Date()
    /// 小助手：功能键（note …）和交给它的任务
    var helper: String? = nil
    var task: String? = nil
    /// 小助手：running / done / failed / stopped；确认卡：pending / allowed / rejected / expired
    var status: String? = nil
    var calls: [AsstCall]? = nil
    /// 确认卡：要跑的命令和原因
    var command: String? = nil
    var reason: String? = nil
    /// 这一轮用的底层
    var backend: String? = nil
}

/// 一个小助手的说明（来自 assistant/helpers/<功能>.md）
struct HelperSpec {
    let key: String
    let name: String
    /// 给总管看的一句话（说明文件里第一行 > 开头的）
    let brief: String
    let body: String
}

enum AssistFiles {
    static var dir: String { (Paths.home as NSString).appendingPathComponent("assistant") }
    static var helpers: String { (dir as NSString).appendingPathComponent("helpers") }
    static var work: String { (dir as NSString).appendingPathComponent("work") }
    static var chat: String { (dir as NSString).appendingPathComponent("chat.json") }
    static let keys = ["todo", "note", "conv", "run", "action", "yzj"]
    static let names = ["todo": "AI 待办小助手", "note": "备忘小助手", "conv": "对话小助手", "run": "进行中小助手", "action": "动作小助手", "yzj": "云之家小助手"]

    static func fill(_ s: String) -> String { s.replacingOccurrences(of: "{{CLI}}", with: HubPaths.cliCommand) }

    static func load(_ key: String) -> HelperSpec? {
        let p = (helpers as NSString).appendingPathComponent(key + ".md")
        guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        let lines = t.components(separatedBy: "\n")
        let name = lines.first(where: { $0.hasPrefix("# ") }).map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) } ?? names[key] ?? key
        let brief = lines.first(where: { $0.hasPrefix(">") }).map { String($0.dropFirst()).trimmingCharacters(in: .whitespaces) } ?? ""
        return HelperSpec(key: key, name: name, brief: brief, body: fill(t))
    }
    static var all: [HelperSpec] { keys.compactMap(load) }

    static func coordinator() -> String? {
        let p = (helpers as NSString).appendingPathComponent("coordinator.md")
        guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { return nil }
        let list = all.map { "- \($0.key)（\($0.name)）：\($0.brief)" }.joined(separator: "\n")
        return fill(t.replacingOccurrences(of: "{{HELPERS}}", with: list))
    }

    /// 小助手的系统说明：通用规则 + 它自己的说明文件
    static func helperSystem(_ h: HelperSpec) -> String {
        """
        【桌宠助手 · \(h.name)】你是桌宠「个人工作台」里的\(h.name)，只负责这一个功能。总管把主人一句话里归你的那部分交给了你。
        规则：
        - 只用这组命令干活：\(HubPaths.cliCommand) \(h.key) <命令> [--参数 值]。用 shell 直接运行，一次一条，不要加 cd、管道、分号、重定向，也不要用 jq 之类处理输出（输出本来就是 JSON，自己读）。
        - 不要读写别的文件、不要跑别的命令、不要运行 worktrack、不要登记对话跟进、不要用子代理。
        - 改东西的操作（新建、修改、删除、回复、运行、标记）不用再问主人，直接执行；执行前先用列出类命令找准对象，执行后看返回结果核对。
        - 只有判断不了时（比如好几条都可能是主人说的那条、缺少必须的信息）才停下，在最后写「需要主人确认：……」并列出选项，不要猜。
        - 干完用中文写几句话交回总管：做了什么、结果（数字、标题、编号），有没有没做成的和原因。不要贴原始 JSON。

        以下是这个功能的说明：

        \(h.body)
        """
    }
}

enum AssistPolicy: Equatable {
    case allow, reject(String), ask

    /// 授权判断。helper 是发起请求的小助手（总管发起时为 nil）
    static func decide(_ cmd: String, helper: String?) -> AssistPolicy {
        let c = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.contains("worktrack") { return .reject("不登记对话跟进，自动拒绝") }
        guard let rest = stripCLI(c), !hasShellOps(c) else { return .ask }
        let group = rest.split(separator: " ").first.map(String.init) ?? ""
        guard AssistFiles.keys.contains(group) || group == "ping" || group == "help" else { return .ask }
        if let h = helper, group != h, group != "ping", group != "help" { return .ask }
        return .allow
    }

    /// 去掉前面的命令行路径（和 --home 参数），返回剩下的部分；不是我们的命令行就是 nil
    static func stripCLI(_ c: String) -> String? {
        let cli = HubPaths.cli
        let tilde = cli.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        var s = c
        for pre in ["python3 ", "/usr/bin/python3 "] where s.hasPrefix(pre) { s = String(s.dropFirst(pre.count)).trimmingCharacters(in: .whitespaces) }
        var matched = false
        for p in [cli, "'" + cli + "'", "\"" + cli + "\"", tilde, "notchctl"] where s.hasPrefix(p + " ") || s == p {
            s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces); matched = true; break
        }
        guard matched else { return nil }
        if s.hasPrefix("--home ") {
            let parts = s.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2 else { return nil }
            let h = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            guard h == Paths.home else { return nil }    // 只认当前这份数据
            s = parts.count > 2 ? parts[2] : ""
        }
        return s
    }

    /// 引号外有没有 ; & | ` $( > < 换行 这类会拼出别的命令的写法
    static func hasShellOps(_ c: String) -> Bool {
        var q: Character? = nil
        var prev: Character = " "
        for ch in c {
            if let qq = q {
                if ch == qq { q = nil }
                else if qq == "\"" && (ch == "`" || (prev == "$" && ch == "(")) { return true }
            } else if ch == "'" || ch == "\"" {
                q = ch
            } else if ";&|`<>\n".contains(ch) || (prev == "$" && ch == "(") {
                return true
            }
            prev = ch
        }
        return q != nil
    }
}

// MARK: - 状态和流程

@MainActor
final class AssistantStore: ObservableObject {
    static let shared = AssistantStore()
    static let backendKey = "assistantBackend"

    @Published private(set) var messages: [AsstMsg] = []
    @Published private(set) var busy = false
    @Published private(set) var phase = ""
    @Published var backend: AssistBackend {
        didSet { if backend != oldValue { UserDefaults.standard.set(backend.rawValue, forKey: Self.backendKey); dropBoss() } }
    }
    /// 测试用：确认卡自动按这个回答（nil = 等主人点）
    var autoAnswer: Bool? = nil

    private var conns: [AssistBackend: ACPConn] = [:]
    private var boss: (backend: AssistBackend, session: String, primed: Bool)?
    private enum Role { case boss, helper(msg: String, key: String) }
    private var roles: [String: Role] = [:]
    /// 总管这一轮的回答：hidden 时收进 capture（分派用的 JSON，不显示），visible 时写进这条消息
    private var bossCapture = ""
    private var bossVisible: String? = nil
    private var helperText: [String: String] = [:]
    private var callMsg: [String: String] = [:]
    private var permWait: [String: CheckedContinuation<Bool, Never>] = [:]
    private var active: Set<String> = []
    private var stopped = false

    init() {
        backend = AssistBackend(rawValue: UserDefaults.standard.string(forKey: Self.backendKey) ?? "") ?? AssistBackend.available.first ?? .kiro
        load()
    }

    // MARK: 存取
    private func load() {
        guard let d = FileManager.default.contents(atPath: AssistFiles.chat) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard var m = try? dec.decode([AsstMsg].self, from: d) else { return }
        // 重启时还没跑完的，其实已经断了
        for i in m.indices {
            if m[i].role == .helper && m[i].status == "running" { m[i].status = "stopped"; if m[i].text.isEmpty { m[i].text = "桌宠重启，这次没跑完" } }
            if m[i].role == .perm && m[i].status == "pending" { m[i].status = "expired" }
        }
        messages = m
    }
    private var saveQueued = false
    private func save() {
        guard !saveQueued else { return }
        saveQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveQueued = false
                try? FileManager.default.createDirectory(atPath: AssistFiles.dir, withIntermediateDirectories: true)
                let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
                if let b = try? enc.encode(self.messages.suffix(400)) { try? b.write(to: URL(fileURLWithPath: AssistFiles.chat), options: .atomic) }
            }
        }
    }
    func saveNow() {
        try? FileManager.default.createDirectory(atPath: AssistFiles.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let b = try? enc.encode(messages.suffix(400)) { try? b.write(to: URL(fileURLWithPath: AssistFiles.chat), options: .atomic) }
    }

    private func idx(_ id: String) -> Int? { messages.lastIndex { $0.id == id } }
    @discardableResult
    private func append(_ m: AsstMsg) -> String { messages.append(m); save(); return m.id }
    private func edit(_ id: String, _ f: (inout AsstMsg) -> Void) {
        guard let i = idx(id) else { return }
        f(&messages[i]); save()
    }

    func clear() {
        guard !busy else { return }
        messages = []
        dropBoss()
        saveNow()
    }

    /// 换底层或清空后，总管下次重新开会话
    private func dropBoss() {
        guard !busy else { return }
        boss = nil
        for (b, c) in conns where b != backend { c.stop(); conns[b] = nil }
    }

    /// 上面一行显示的状态
    var statusText: String {
        if messages.contains(where: { $0.role == .perm && $0.status == "pending" }) { return "等你确认" }
        let run = messages.filter { $0.role == .helper && $0.status == "running" }.compactMap { $0.helper.flatMap { AssistFiles.names[$0] } }
        if !run.isEmpty { return run.joined(separator: "、") + "在跑" }
        return phase
    }

    // MARK: 发一句话
    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        append(AsstMsg(role: .user, text: t, backend: backend.rawValue))
        busy = true; stopped = false
        Task {
            await self.turn(t)
            self.busy = false; self.phase = ""
            self.saveNow()
        }
    }

    func stop() {
        guard busy else { return }
        stopped = true
        phase = "正在停止…"
        if let c = conns[backend] { for s in active { c.cancel(s) } }
        for (id, w) in permWait { w.resume(returning: false); edit(id) { $0.status = "rejected" } }
        permWait = [:]
    }

    private func connection() async throws -> ACPConn {
        if let c = conns[backend], c.alive { return c }
        let c = ACPConn(backend)
        let b = backend
        c.onUpdate = { [weak self] sid, u in self?.update(sid, u) }
        c.onPermission = { [weak self] req in await self?.permission(req) }
        c.onExit = { [weak self] _ in
            guard let self else { return }
            if self.conns[b] === c { self.conns[b] = nil }
            if self.boss?.backend == b { self.boss = nil }
        }
        try FileManager.default.createDirectory(atPath: AssistFiles.work, withIntermediateDirectories: true)
        try c.start(cwd: AssistFiles.work)
        conns[b] = c
        try await c.initialize()
        return c
    }

    private func turn(_ text: String) async {
        let b = backend
        do {
            guard let sys = AssistFiles.coordinator() else { throw ACPError(message: "缺少总管说明文件 assistant/helpers/coordinator.md，重新跑一次 install.sh") }
            phase = "正在连 \(b.label)…"
            let c = try await connection()
            if boss == nil || boss?.backend != b {
                let sid = try await c.newSession(cwd: AssistFiles.work, system: sys)
                boss = (b, sid, c.systemPromptInSession)
                roles[sid] = .boss
                freshBoss.insert(sid)
            }
            guard let bs = boss else { return }
            var prompt = ""
            if !bs.primed { prompt += sys + "\n\n"; boss?.primed = true }
            // 新开的总管会话：带上最近几轮对话
            if freshBoss.remove(bs.session) != nil {
                let rc = recap()
                if !rc.isEmpty { prompt += "（之前在这个页签里的对话，供参考）\n" + rc + "\n\n" }
            }
            prompt += "主人说：" + text
            phase = "总管在判断归谁…"
            bossCapture = ""; bossVisible = nil
            active.insert(bs.session)
            defer { active.remove(bs.session) }
            _ = try await c.prompt(bs.session, prompt, timeout: 240)
            if stopped { append(AsstMsg(role: .error, text: "已停止")); return }
            switch Self.parsePlan(bossCapture) {
            case .reply(let r): append(AsstMsg(role: .boss, text: r, backend: b.rawValue))
            case .ask(let q): append(AsstMsg(role: .boss, text: q, backend: b.rawValue))
            case .tasks(let ts):
                phase = "总管把活分给了 " + ts.map { AssistFiles.names[$0.helper] ?? $0.helper }.joined(separator: "、")
                let results = await runHelpers(c, ts)
                if stopped { append(AsstMsg(role: .error, text: "已停止")); return }
                phase = "总管在汇报…"
                let mid = append(AsstMsg(role: .boss, text: "", backend: b.rawValue))
                bossVisible = mid
                var p2 = "【小助手结果】\n"
                for r in results { p2 += "- \(r.name)（任务：\(r.task)）\(r.ok ? "" : "【没跑成】")：\(r.text)\n" }
                p2 += "\n请直接用中文向主人汇报：先说结论，几句话说清做了什么、结果如何；小助手说需要主人确认的，把问题转述给主人。不要输出 JSON，不要运行任何命令。"
                _ = try await c.prompt(bs.session, p2, timeout: 240)
                bossVisible = nil
                if let i = idx(mid), messages[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    edit(mid) { $0.text = results.map { "\($0.name)：\($0.text)" }.joined(separator: "\n") }
                }
            }
        } catch {
            bossVisible = nil
            append(AsstMsg(role: .error, text: (error as? ACPError)?.message ?? error.localizedDescription))
        }
    }

    private var freshBoss: Set<String> = []

    /// 最近几轮主人和总管说的话（不含刚发的这一句）
    private func recap() -> String {
        let l = messages.dropLast().filter { $0.role == .user || $0.role == .boss }.suffix(12)
        return l.map { ($0.role == .user ? "主人：" : "总管：") + String($0.text.prefix(300)) }.joined(separator: "\n")
    }

    enum Plan: Equatable { case tasks([PlanTask]), reply(String), ask(String) }
    struct PlanTask: Equatable { var helper: String; var task: String }

    /// 从总管的回答里取出 JSON；取不出来就当作直接回答
    static func parsePlan(_ text: String) -> Plan {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let a = t.firstIndex(of: "{"), let z = t.lastIndex(of: "}"), a < z,
           let j = try? JSONSerialization.jsonObject(with: Data(t[a...z].utf8)) as? [String: Any] {
            if let ts = j["tasks"] as? [[String: Any]] {
                let l = ts.compactMap { x -> PlanTask? in
                    guard let h = x["helper"] as? String, AssistFiles.keys.contains(h) else { return nil }
                    return PlanTask(helper: h, task: (x["task"] as? String) ?? "")
                }
                if !l.isEmpty { return .tasks(l) }
            }
            if let q = j["ask"] as? String, !q.isEmpty { return .ask(q) }
            if let r = j["reply"] as? String, !r.isEmpty { return .reply(r) }
        }
        return .reply(t.isEmpty ? "（总管没有回答）" : t)
    }

    struct HelperResult { var name: String; var task: String; var text: String; var ok: Bool }

    private func runHelpers(_ c: ACPConn, _ ts: [PlanTask]) async -> [HelperResult] {
        var ids: [String] = []
        for t in ts {
            ids.append(append(AsstMsg(role: .helper, helper: t.helper, task: t.task, status: "running", calls: [], backend: backend.rawValue)))
        }
        return await withTaskGroup(of: (Int, HelperResult).self) { g in
            for (i, t) in ts.enumerated() {
                let mid = ids[i]
                g.addTask { @MainActor in (i, await self.runHelper(c, t, mid)) }
            }
            var out: [(Int, HelperResult)] = []
            for await r in g { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    private func runHelper(_ c: ACPConn, _ t: PlanTask, _ mid: String) async -> HelperResult {
        let name = AssistFiles.names[t.helper] ?? t.helper
        guard let spec = AssistFiles.load(t.helper) else {
            edit(mid) { $0.status = "failed"; $0.text = "缺少说明文件 assistant/helpers/\(t.helper).md" }
            return HelperResult(name: name, task: t.task, text: "缺少说明文件", ok: false)
        }
        let sys = AssistFiles.helperSystem(spec)
        do {
            let sid = try await c.newSession(cwd: AssistFiles.work, system: sys)
            roles[sid] = .helper(msg: mid, key: t.helper)
            helperText[sid] = ""
            active.insert(sid)
            defer { active.remove(sid); c.close(sid) }
            let p = (c.systemPromptInSession ? "" : sys + "\n\n") + "任务：" + t.task
            let stop = try await c.prompt(sid, p, timeout: 900)
            let text = (helperText[sid] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ok = !stopped && stop != "cancelled"
            edit(mid) { $0.status = ok ? "done" : "stopped"; $0.text = text.isEmpty ? (ok ? "（没有交回结果）" : "已停止") : text }
            return HelperResult(name: name, task: t.task, text: text.isEmpty ? "没有交回结果" : text, ok: ok)
        } catch {
            let m = (error as? ACPError)?.message ?? error.localizedDescription
            edit(mid) { $0.status = "failed"; $0.text = m }
            return HelperResult(name: name, task: t.task, text: m, ok: false)
        }
    }

    // MARK: 底层发来的进展
    private func update(_ sid: String, _ u: [String: Any]) {
        let kind = (u["sessionUpdate"] as? String) ?? ""
        switch roles[sid] {
        case .boss?:
            if kind == "agent_message_chunk", let t = (u["content"] as? [String: Any])?["text"] as? String {
                if let v = bossVisible { edit(v) { $0.text += t } } else { bossCapture += t }
            }
        case .helper(let mid, _)?:
            switch kind {
            case "agent_message_chunk":
                if let t = (u["content"] as? [String: Any])?["text"] as? String { helperText[sid, default: ""] += t }
            case "tool_call", "tool_call_update":
                guard let cid = u["toolCallId"] as? String else { return }
                callMsg[cid] = mid
                let raw = u["rawInput"] as? [String: Any]
                let cmd = (raw?["command"] as? String) ?? ""
                let title = (u["title"] as? String) ?? ""
                let st = (u["status"] as? String) ?? ""
                var out = ""
                if let cs = u["content"] as? [[String: Any]] {
                    out = cs.compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: "\n")
                }
                if out.isEmpty, let ro = u["rawOutput"] as? String { out = ro }
                if out.isEmpty, let ro = u["rawOutput"] as? [String: Any], let items = ro["items"] as? [[String: Any]] {
                    out = items.compactMap { (($0["Json"] as? [String: Any])?["stdout"] as? String) }.joined(separator: "\n")
                }
                edit(mid) { m in
                    var calls = m.calls ?? []
                    if let i = calls.firstIndex(where: { $0.id == cid }) {
                        if !cmd.isEmpty { calls[i].command = cmd }
                        if !title.isEmpty { calls[i].title = title }
                        if !st.isEmpty { calls[i].status = st }
                        if !out.isEmpty { calls[i].output = String(out.prefix(1500)) }
                    } else {
                        calls.append(AsstCall(id: cid, title: title, command: cmd.isEmpty ? title : cmd, status: st.isEmpty ? "pending" : st, output: String(out.prefix(1500))))
                    }
                    m.calls = calls
                }
            default: break
            }
        case nil: break
        }
    }

    // MARK: 授权
    private func permission(_ r: ACPPermission) async -> String? {
        let allowId = r.options.first { $0.kind == "allow_once" }?.id ?? "allow_once"
        let rejectId = r.options.first { $0.kind == "reject_once" }?.id ?? "reject_once"
        var helperKey: String? = nil
        if case .helper(_, let k)? = roles[r.sessionId] { helperKey = k }
        // 灵基的授权请求里没有命令原文，按 toolCallId 去对之前的 tool_call
        var cmd = r.command
        let mid = callMsg[r.toolCallId]
        if cmd.isEmpty, let mid, let m = messages.last(where: { $0.id == mid }), let call = m.calls?.first(where: { $0.id == r.toolCallId }) { cmd = call.command }
        func mark(_ s: String) {
            guard let mid else { return }
            edit(mid) { m in if let i = m.calls?.firstIndex(where: { $0.id == r.toolCallId }) { m.calls?[i].auth = s } }
        }
        switch AssistPolicy.decide(cmd, helper: helperKey) {
        case .allow: mark("自动允许"); return allowId
        case .reject(let why): mark(why); return rejectId
        case .ask: break
        }
        if stopped { return rejectId }
        let who = helperKey.flatMap { AssistFiles.names[$0] } ?? "总管"
        let pid = append(AsstMsg(role: .perm, text: who + "想做一件需要你确认的事", helper: helperKey, status: "pending",
                                 command: cmd.isEmpty ? r.title : cmd, reason: r.reason, backend: backend.rawValue))
        let ok: Bool
        if let a = autoAnswer { ok = a }
        else { ok = await withCheckedContinuation { c in permWait[pid] = c } }
        edit(pid) { $0.status = ok ? "allowed" : "rejected" }
        mark(ok ? "主人允许" : "主人拒绝")
        return ok ? allowId : rejectId
    }

    /// 确认卡上的按钮：允许这一次 / 拒绝
    func answer(_ msgId: String, allow: Bool) {
        guard let w = permWait.removeValue(forKey: msgId) else { return }
        w.resume(returning: allow)
    }

    /// 截图用：直接放一组消息
    func setDemo(_ m: [AsstMsg], busy b: Bool = false, phase p: String = "") { messages = m; busy = b; phase = p }
}
