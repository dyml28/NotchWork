import Foundation

// MARK: - 灵基 Build：助手里总管和 bot 可选的一种来源，走本机 linky 命令行的 build 命令组（不是 ACP）
// 和「灵基（lingee-cli）」是两回事：那个是灵基的命令行 AI；这个是让本机灵基客户端里的 Build 发起一次对话。
// 实测（2026-12，linky 2026.12.15）：
//   - build options --json：conversation.experts 是对话能选的智能体（ai_partner_id、name、description、installed），
//     task.expert_teams 是智能体团队，只在任务模式用。chat start 没有选团队的参数，所以对话只能在智能体里挑。
//   - chat start 必须带 --agent（不带报「请先选择智能体」）；options 里没有标默认的智能体，
//     所以「不指定」= 用第一个已装的智能体（都没装就用第一个）。
//   - 没有「在某个会话里接着说」的命令，每次 start 都是新会话；接着聊靠桌宠把最近几轮摘要带上（和换底层时一样）。
//   - chat start 不带 --no-reply 时，偶尔在请求还是 accepted 时就报「会话没建好」退出。所以桌宠自己分三步：
//     start --no-reply 拿请求号 → 每 2 秒 status 直到有会话号 → result --wait 等回复。
//   - 报 build_device_ambiguous（多台电脑在线）时：从报错里找名字和本机对得上的那台，带 --device 重试一次；找不到就把原因显示出来。
// 设置 → 外部工具里有单独一行「灵基 Build」的开关（id linky-build），只管助手里能不能选它，不影响工作项页签。

struct BuildAgent: Equatable, Sendable {
    var id: String
    var name: String
    var desc: String
    var installed: Bool
}

struct BuildOptions: Sendable {
    var agents: [BuildAgent]
    var models: [ModelOpt]
    var at: Date
    /// 智能体那一项没查到时的原因（其余照常）
    var agentProblem: String? = nil

    /// 给总管挑的名单：已装的；一个都没装就全部
    var choices: [BuildAgent] { let i = agents.filter(\.installed); return i.isEmpty ? agents : i }
    /// 不指定时用的：第一个已装的
    var fallback: BuildAgent? { choices.first }
    func agent(_ id: String?) -> BuildAgent? { id.flatMap { i in agents.first { $0.id == i } } }

    static func parse(_ j: [String: Any]) -> BuildOptions {
        let conv = (j["conversation"] as? [String: Any]) ?? [:]
        let ex = (conv["experts"] as? [String: Any]) ?? [:]
        let agents = ((ex["items"] as? [[String: Any]]) ?? []).compactMap { a -> BuildAgent? in
            guard let id = a["ai_partner_id"] as? String, !id.isEmpty else { return nil }
            var d = ((a["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if d.isEmpty, let sk = a["skills"] as? [[String: Any]], !sk.isEmpty {
                d = "会：" + sk.prefix(6).compactMap { ($0["display_name"] as? String) ?? ($0["name"] as? String) }.joined(separator: "、")
            }
            let inst: Bool = (a["installed"] as? Bool) ?? ((a["installed"] as? String).map { $0.lowercased() == "true" } ?? true)
            return BuildAgent(id: id, name: (a["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id, desc: d, installed: inst)
        }
        var seen = Set<String>()
        let models = (((conv["models"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []).compactMap { m -> ModelOpt? in
            guard let p = m["provider_id"] as? String, let mid = m["model_id"] as? String, !p.isEmpty, !mid.isEmpty else { return nil }
            let id = p + "/" + mid
            guard seen.insert(id).inserted else { return nil }
            return ModelOpt(id: id, name: (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id)
        }
        var why: String? = nil
        if let st = ex["status"] as? String, st != "ok" {
            why = ((ex["error"] as? String) ?? (ex["notice"] as? String) ?? st)
        } else if agents.isEmpty { why = "Build 没有可用的智能体" }
        return BuildOptions(agents: agents, models: models, at: Date(), agentProblem: why)
    }
}

/// 一次 linky 调用失败
struct BuildFail: Error, Sendable {
    var code: String
    var message: String
    var details: [String: String] = [:]
    /// 本机电脑编号的候选（多台电脑在线时从报错里取的：编号 → 名字）
    var devices: [(id: String, name: String)] = []
}

/// 叫停一次 Build 对话（主人点「停止」）
final class BuildCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var procs: [Process] = []
    private(set) var stopped = false
    func add(_ p: Process) { lock.lock(); procs.append(p); let s = stopped; lock.unlock(); if s, p.isRunning { p.terminate() } }
    func stop() { lock.lock(); stopped = true; let ps = procs; lock.unlock(); for p in ps where p.isRunning { p.terminate() } }
}

enum BuildRuntime {
    static let toolId = "linky-build"
    /// 测试用：换成假的 linky
    static var exeOverride: String? = nil

    /// 本机的 linky：先按 PATH 找，再看它默认装的位置
    static var exe: String? {
        if let o = exeOverride { return FileManager.default.isExecutableFile(atPath: o) ? o : nil }
        if let p = ToolFinder.find("linky") { return p }
        if ToolFinder.isolated { return nil }
        let d = NSHomeDirectory() + "/.linky/bin/linky"
        return FileManager.default.isExecutableFile(atPath: d) ? d : nil
    }
    /// 装了、开关开着
    static var on: Bool { exe != nil && ToolSwitch.allowed(toolId) }
    static var switchedOff: Bool { exe != nil && !ToolSwitch.allowed(toolId) }

    // MARK: 能不能用（没登录、本机 Build 查不到智能体）：结果记 12 小时

    private static let healthKey = "buildHealth"
    private static var healthMem: AIHealth? = {
        guard let d = UserDefaults.standard.data(forKey: healthKey) else { return nil }
        return try? JSONDecoder().decode(AIHealth.self, from: d)
    }()
    static var memoryOnly = false
    private static let lock = NSLock()

    static var health: AIHealth? {
        lock.lock(); let h = healthMem; lock.unlock()
        guard let h, Date().timeIntervalSince(h.at) < AIHealth.ttl, h.path == (exe ?? "") else { return nil }
        return h
    }
    static func setHealth(_ h: AIHealth?) {
        lock.lock(); healthMem = h; lock.unlock()
        guard !memoryOnly else { return }
        if let h, let d = try? JSONEncoder().encode(h) { UserDefaults.standard.set(d, forKey: healthKey) } else { UserDefaults.standard.removeObject(forKey: healthKey) }
    }
    static var unusable: Bool { health?.state == .unusable }

    /// 检测：查一次可选项（顺带知道登没登录、本机 Build 有没有智能体）
    @discardableResult
    static func checkHealth() async -> AIHealth {
        guard let e = exe else { let h = AIHealth(state: .unusable, reason: "本机没装 linky 命令行"); return h }
        var h: AIHealth
        switch await options(force: true) {
        case .success(let o):
            h = o.agentProblem.map { AIHealth(state: .unusable, reason: $0) } ?? AIHealth(state: .ok, reason: "\(o.choices.count) 个智能体可选")
        case .failure(let f):
            h = AIHealth(state: f.code == "timeout" ? .unknown : .unusable, reason: f.message)
        }
        h.path = e; h.at = Date()
        setHealth(h)
        return h
    }

    // MARK: 可选项（缓存 10 分钟，别每句话都查）

    private static var cached: BuildOptions? = nil
    static let optionsTTL: TimeInterval = 600

    static func options(force: Bool = false) async -> Result<BuildOptions, BuildFail> {
        let c = readCache()
        if !force, let c, Date().timeIntervalSince(c.at) < optionsTTL { return .success(c) }
        switch await call(["build", "options"], timeout: 60) {
        case .success(let j):
            let o = BuildOptions.parse(j)
            writeCache(o)
            if !o.models.isEmpty { let ms = o.models; Task { @MainActor in ModelCatalog.shared.putBuild(ms) } }
            return .success(o)
        case .failure(let f): return .failure(f)
        }
    }
    static func forgetOptions() { writeCache(nil) }
    private static func readCache() -> BuildOptions? { lock.lock(); defer { lock.unlock() }; return cached }
    private static func writeCache(_ o: BuildOptions?) { lock.lock(); cached = o; lock.unlock() }

    // MARK: 跑 linky

    /// 记住的本机电脑编号（多台电脑在线时找出来的）
    static var device: String? {
        get { UserDefaults.standard.string(forKey: "buildDevice").flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue ?? "", forKey: "buildDevice") }
    }

    /// 跑一条 linky 命令，拿 JSON。多台电脑在线时认出本机那台重试一次
    static func call(_ args: [String], timeout: TimeInterval, cancel: BuildCancel? = nil) async -> Result<[String: Any], BuildFail> {
        let r = await callOnce(args, timeout: timeout, device: device, cancel: cancel)
        if case .failure(let f) = r, f.code == "build_device_ambiguous" {
            if let mine = localDevice(f.devices) {
                device = mine
                return await callOnce(args, timeout: timeout, device: mine, cancel: cancel)
            }
            return .failure(BuildFail(code: f.code, message: "好几台电脑的 Build 同时在线，桌宠认不出哪台是这台电脑" + (f.devices.isEmpty ? "" : "（在线的：" + f.devices.map { $0.name.isEmpty ? $0.id : $0.name }.joined(separator: "、") + "）") + "：先关掉别的电脑上的灵基客户端再试。原话：" + f.message))
        }
        return r
    }

    private static func callOnce(_ args: [String], timeout: TimeInterval, device: String?, cancel: BuildCancel?) async -> Result<[String: Any], BuildFail> {
        guard let e = exe else { return .failure(BuildFail(code: "missing", message: "本机没找到 linky 命令行：先装好并在终端运行 linky login")) }
        if cancel?.stopped == true { return .failure(BuildFail(code: "stopped", message: "已停止")) }
        var a = args + ["--json", "--user-prompt", "桌宠助手（灵基 Build 来源）"]
        if let device { a += ["--device", device] }
        let o = await ActionProc.run(e, a, cwd: NSTemporaryDirectory(), env: ActionProc.env(forExe: e), timeout: timeout, register: { p in cancel?.add(p) })
        if cancel?.stopped == true { return .failure(BuildFail(code: "stopped", message: "已停止")) }
        if o.timedOut { return .failure(BuildFail(code: "timeout", message: "linky 超过 \(Int(timeout)) 秒没回应")) }
        let out = (try? JSONSerialization.jsonObject(with: o.out)) as? [String: Any]
        if o.code == 0, let out { return .success(out) }
        let f = failure(String(decoding: o.err, as: UTF8.self), code: o.code)
        return .failure(f)
    }

    /// linky 失败时 stderr 最后一行是 {"error":{code,message,details,hint}}；翻成主人看得懂的一句
    static func failure(_ stderr: String, code rc: Int32) -> BuildFail {
        var code = "", msg = "", hint = ""
        var details: [String: Any] = [:]
        for line in stderr.split(separator: "\n").reversed() {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix("{"), let j = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any], let e = j["error"] as? [String: Any] else { continue }
            code = (e["code"] as? String) ?? ""; msg = (e["message"] as? String) ?? ""; hint = (e["hint"] as? String) ?? ""
            details = (e["details"] as? [String: Any]) ?? [:]
            break
        }
        if msg.isEmpty {
            msg = AIRunner.errSummary(AI.clean(stderr))
            if msg.isEmpty { msg = "linky 没跑成功（退出码 \(rc)）" }
        }
        var f = BuildFail(code: code, message: msg)
        for (k, v) in details { f.details[k] = "\(v)" }
        f.devices = devices(in: details)
        let low = code.lowercased()
        if code == "lingee_token_missing" || code == "build_login_missing" {
            f.message = "本机 Build 没登录：在灵基客户端里打开一次研发协同，再试"
        } else if rc == 4 || low.contains("login") || low.contains("unauthor") || (msg.contains("登录") && !low.hasPrefix("build_")) {
            f.message = "Linky 没登录或登录过期：在终端运行一次 linky login，再试"
        } else if code == "build_wait_timeout" {
            f.message = "本机 Build 没接手这次对话：确认灵基客户端开着，再试"
        } else if code == "build_expert_not_allowed" {
            f.message = "选的 Build 智能体用不了：" + msg
        } else if !hint.isEmpty, !msg.contains(hint) {
            f.message = msg + "（" + hint + "）"
        }
        return f
    }

    /// 报错里列的电脑（找 id / device_id 和 name / device_name / hostname 成对的）
    static func devices(in o: Any) -> [(id: String, name: String)] {
        var out: [(String, String)] = []
        func walk(_ x: Any) {
            if let d = x as? [String: Any] {
                let id = (d["device_id"] as? String) ?? (d["id"] as? String)
                let nm = (d["device_name"] as? String) ?? (d["name"] as? String) ?? (d["hostname"] as? String) ?? (d["host_name"] as? String)
                if let id, !id.isEmpty, nm != nil || d["device_id"] != nil { out.append((id, nm ?? "")) }
                for v in d.values { walk(v) }
            } else if let a = x as? [Any] { for v in a { walk(v) } }
        }
        walk(o)
        return out
    }

    /// 候选里哪台是这台电脑（按电脑名字比）
    static func localDevice(_ cands: [(id: String, name: String)], names: [String]? = nil) -> String? {
        let mine = (names ?? localNames).map(norm).filter { !$0.isEmpty }
        let hit = cands.filter { c in let n = norm(c.name); return !n.isEmpty && mine.contains { $0 == n || n.contains($0) || $0.contains(n) } }
        return hit.count == 1 ? hit[0].id : nil
    }
    static var localNames: [String] {
        [Host.current().localizedName ?? "", ProcessInfo.processInfo.hostName, ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")]
    }
    private static func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "") }

    // MARK: 一次对话

    struct Reply: Sendable { var text: String; var session: String; var model: String }

    /// 发起一次 Build 对话并等回复。context 作为给 AI 的补充上下文（主人在 Build 里看不到），超过 2 万字时并进消息里。
    /// 权限一律显式给完全权限（主人定的：总管和 bot 都一样，不靠 Build 的默认值）
    static let sandbox = "full-access"
    static func chat(message: String, context: String?, agent: String, model: String?, timeout: TimeInterval,
                     cancel: BuildCancel? = nil) async -> Result<Reply, BuildFail> {
        var msg = message
        var ctxFile: String? = nil
        if let c = context?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            if c.count <= 19_000 {
                let p = NSTemporaryDirectory() + "nw-build-\(UUID().uuidString.prefix(8)).md"
                if (try? c.write(toFile: p, atomically: true, encoding: .utf8)) != nil { ctxFile = p } else { msg = c + "\n\n" + msg }
            } else { msg = c + "\n\n" + msg }
        }
        defer { if let p = ctxFile { try? FileManager.default.removeItem(atPath: p) } }
        var a = ["build", "chat", "start", "--message", msg, "--agent", agent, "--no-reply"]
        if let m = model, !m.isEmpty { a += ["--model", m] }
        a += ["--sandbox", sandbox]
        if let p = ctxFile { a += ["--context-file", p] }
        // 1) 下发，拿请求号
        let rid: String
        switch await call(a, timeout: 90, cancel: cancel) {
        case .failure(let f): return .failure(f)
        case .success(let j):
            if let s = j["session_id"] as? String, !s.isEmpty { return await result(s, timeout: timeout, cancel: cancel) }
            guard let r = (j["request_id"] as? String) ?? (j["request_id"] as? NSNumber)?.stringValue else {
                return .failure(BuildFail(code: "bad_output", message: "Build 没给请求号"))
            }
            rid = r
        }
        // 2) 等本机 Build 建好会话（最多 2 分钟）
        let until = Date().addingTimeInterval(120)
        var sid: String? = nil
        while Date() < until {
            if cancel?.stopped == true { return .failure(BuildFail(code: "stopped", message: "已停止")) }
            switch await call(["build", "chat", "status", rid], timeout: 30, cancel: cancel) {
            case .failure(let f) where f.code != "timeout": return .failure(f)
            case .success(let j):
                if let s = j["session_id"] as? String, !s.isEmpty { sid = s; break }
                let st = (j["status"] as? String) ?? ""
                if ["failed", "expired", "unknown", "rejected", "cancelled"].contains(st) {
                    let why = (j["error"] as? String) ?? (j["message"] as? String) ?? (j["reason"] as? String) ?? ""
                    return .failure(BuildFail(code: "build_" + st, message: "本机 Build 没接这次对话（\(st)）" + (why.isEmpty ? "" : "：" + why)))
                }
            default: break
            }
            if sid != nil { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        guard let sid else { return .failure(BuildFail(code: "build_wait_timeout", message: "本机 Build 2 分钟没接手这次对话：确认灵基客户端开着，再试")) }
        // 3) 等回复
        return await result(sid, timeout: timeout, cancel: cancel)
    }

    static func result(_ sid: String, timeout: TimeInterval, cancel: BuildCancel?) async -> Result<Reply, BuildFail> {
        switch await call(["build", "chat", "result", sid, "--wait", "--timeout", "\(Int(max(timeout, 30)))s"], timeout: timeout + 60, cancel: cancel) {
        case .failure(let f):
            if f.code == "build_reply_timeout" || f.code == "timeout" {
                return .failure(BuildFail(code: "build_reply_timeout", message: "Build 超过 \(Int(timeout / 60)) 分钟没回完（可能还在做，或在等权限确认）：到灵基客户端里打开这个会话看看"))
            }
            return .failure(f)
        case .success(let j):
            let st = (j["status"] as? String) ?? ""
            let text = ((j["reply"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if st == "running" { return .failure(BuildFail(code: "build_reply_timeout", message: "Build 超过 \(Int(timeout / 60)) 分钟没回完（可能还在做，或在等权限确认）：到灵基客户端里打开这个会话看看")) }
            if st == "failed" { return .failure(BuildFail(code: "build_failed", message: "Build 这次出错了" + (text.isEmpty ? "" : "：" + String(text.prefix(300))))) }
            return .success(Reply(text: text, session: sid, model: (j["model"] as? String) ?? ""))
        }
    }

    // MARK: 给总管的名单和规则

    /// 这几个 bot 这次在 Build 上跑时，拼在总管这句话前面：Build 能选的智能体，以及分派时怎么写
    static func bossNote(bots: [(key: String, name: String)], options o: BuildOptions) -> String {
        guard !bots.isEmpty else { return "" }
        let list = o.choices.map { "- \($0.id)：\($0.name)" + ($0.desc.isEmpty ? "" : "——" + String($0.desc.prefix(120))) }.joined(separator: "\n")
        return """
        （这一轮里这些 bot 在灵基 Build 上跑：\(bots.map { "\($0.key)（\($0.name)）" }.joined(separator: "、"))。分派给它们时，那条任务里再加两个字段：
        "agent"：从下面的 Build 智能体里挑一个最合适这件事的，写它的编号；没有特别合适的就写空字符串，用 Build 的默认智能体（\(o.fallback?.name ?? "第一个")）。
        "why"：一句话说为什么选它（20 字以内，会显示给主人看）。
        Build 智能体（对话模式不能选智能体团队，只在这些里挑）：
        \(list)
        例：{"tasks":[{"bot":"\(bots[0].key)","task":"……","agent":"\(o.choices.first?.id ?? "")","why":"……"}]}）

        """
    }
}

extension ModelCatalog {
    /// Build 的模型来自 build options（provider/model），不开 ACP 会话
    func putBuild(_ ms: [ModelOpt]) {
        put(.build, ACPModels(via: .setModel, options: ms, current: "", defaultId: ""))
    }
    /// 测试用：换回原来的（nil = 删掉）
    func restore(_ b: AssistBackend, _ e: Entry?) {
        lists[b.rawValue] = e
        if let d = try? JSONEncoder().encode(lists) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
