import AppKit
import Foundation

// MARK: - Kiro Crew：新开会话、接着已有会话说一句
// 全走 Kiro Crew 自带的命令行（跑在本机正在运行的 Kiro Crew 上，跑完就退出）：
//   新开：kirocrew chat --headless --message-file <文件> --cwd <目录> --keep-open --json [--approval-mode trust]
//   接着：kirocrew chat --headless --message-file <文件> --continue-slot <会话位置> --keep-open --json
// 会话位置就是 Kiro Crew 界面里那个会话的编号（chat-数字-数字），界面里开的和命令行开的一样能接着说。
// 会话已经在界面里关掉（只在「历史」里）时，先用界面「历史 → 重新打开」同一个接口把它打开，再接着说。
// 后台跑遇到要人批准、要人回答、超时、报错时，命令行会把会话关掉：跑完再把它重新打开，主人在 Kiro Crew 里还能找到。
// 从不改写 Kiro Crew 的会话记录文件，只读。

struct CrewOut: Sendable, Equatable {
    var status = "error"        // done / asked / timeout / error / no_gateway / not_signed_in / …
    var code: Int32 = 1
    var slot = ""
    var runId = ""
    var answer = ""
    var error = ""
    /// 要人批准 / 回答的事（给主人看的一句话）
    var asks: [String] = []
    /// 原会话打不开、改成新开会话时给的提示
    var note = ""
}

enum CrewCLI {
    static let home = NSHomeDirectory() + "/.kiro/crew"
    /// 一轮最多跑多久（秒）；交给命令行自己的 --timeout，到点它会停下并关好会话
    static let turnTimeout = 1800
    /// 调试：指到别的命令（测试没装时的提示）
    nonisolated(unsafe) static var exeOverride: String? = ProcessInfo.processInfo.environment["NOTCH_CREW_EXE"]

    static func exe() -> String? {
        if let o = exeOverride { return FileManager.default.isExecutableFile(atPath: o) ? o : nil }
        if let p = ToolFinder.find("kirocrew") { return p }
        let fb = home + "/kirocrew-bin/kirocrew"
        return FileManager.default.isExecutableFile(atPath: fb) ? fb : nil
    }
    static var installed: Bool { exe() != nil }
    static let notInstalled = "本机没找到 Kiro Crew（kirocrew 命令）：先装好 Kiro Crew 桌面应用再用"

    // MARK: 读 Kiro Crew 的本地文件（只读）

    /// 会话表：键是「dashboard:会话位置」，值里有 AI 拿到的对话编号 sid 和工作目录 cwd
    static func sessionMap() -> [String: [String: Any]] {
        guard let d = FileManager.default.contents(atPath: home + "/session_map.json"),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o.compactMapValues { $0 as? [String: Any] }
    }

    /// Kiro 对话编号 → Kiro Crew 会话位置（去掉 dashboard: 前缀）和工作目录
    static func slot(forSession sid: String) -> (slot: String, cwd: String)? {
        guard !sid.isEmpty else { return nil }
        for (k, v) in sessionMap() where (v["sid"] as? String) == sid {
            let key = k.hasPrefix("dashboard:") ? String(k.dropFirst("dashboard:".count)) : k
            return (key, (v["cwd"] as? String) ?? "")
        }
        return nil
    }

    /// Kiro Crew 界面里此刻开着的会话
    static func openSlots() -> Set<String> {
        guard let d = FileManager.default.contents(atPath: home + "/open_slots.json"),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ks = o["keys"] as? [String] else { return [] }
        return Set(ks)
    }

    /// 这个会话挂着 Kiro Crew 的自动任务（自动续跑）吗？后台跑完时命令行会把它删掉，所以挂着的不代发
    static func hasLoop(_ slot: String) -> Bool {
        guard let d = FileManager.default.contents(atPath: home + "/autonudge.json"),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let loops = o["loops"] as? [[String: Any]] else { return false }
        return loops.contains { l in
            let k = (l["slot_key"] as? String) ?? ""
            return k == slot || k == "dashboard:" + slot
        }
    }
    static let loopReason = "这个会话挂着 Kiro Crew 的自动任务（自动续跑）：从桌宠后台发消息，跑完会把自动任务停掉，所以不代发，请在 Kiro Crew 里回复"

    static func transcript(_ slot: String) -> String { home + "/sessions/dashboard_" + slot + ".jsonl" }

    /// 会话记录里的一行
    struct Row { var role: String; var content: String }
    static func rows(_ path: String, from offset: UInt64 = 0) -> [Row] {
        guard let h = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        let data = (try? h.readToEnd()) ?? Data()
        var out: [Row] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let r = o["role"] as? String else { continue }
            let c: String
            if let s = o["content"] as? String { c = s }
            else if let arr = o["content"] as? [[String: Any]] { c = arr.compactMap { $0["text"] as? String }.joined(separator: "\n") }
            else { c = "" }
            out.append(Row(role: r, content: c))
        }
        return out
    }

    static func fileSize(_ p: String) -> UInt64 { ((try? FileManager.default.attributesOfItem(atPath: p)[.size]) as? NSNumber)?.uint64Value ?? 0 }

    /// 这一轮（带着命令行标记的那条用户消息之后）最后一条 AI 回复
    static func answer(in rows: [Row], runId: String) -> String {
        let mark = "[headless run cli:\(runId)]"
        guard let i = rows.lastIndex(where: { $0.role == "user" && $0.content.contains(mark) }) else {
            return rows.last(where: { $0.role == "assistant" })?.content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        return rows[(i + 1)...].last(where: { $0.role == "assistant" && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// 过程：最近一条「在做什么」（工具行写着 Tool: 做的事；AI 的话取第一行）
    static func progress(_ rows: [Row]) -> String {
        for r in rows.reversed() {
            let c = r.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if c.isEmpty { continue }
            if r.role == "tool" { return "正在：" + (c.hasPrefix("Tool: ") ? String(c.dropFirst(6)) : c).prefix(80) }
            if r.role == "assistant" { return "AI：" + (c.split(separator: "\n").first.map(String.init) ?? c).prefix(80) }
        }
        return ""
    }

    /// 新开会话时认出是哪个会话：开跑之后新出现、第一条用户消息就是这次种子的那个记录文件
    static func findNewSlot(seed: String, since: Date) -> String? {
        let dir = home + "/sessions"
        let fm = FileManager.default
        let head = String(seed.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasPrefix("dashboard_chat-") && f.hasSuffix(".jsonl") {
            let p = dir + "/" + f
            guard let m = (try? fm.attributesOfItem(atPath: p))?[.creationDate] as? Date, m >= since.addingTimeInterval(-5) else { continue }
            if rows(p).contains(where: { $0.role == "user" && $0.content.contains(head) }) {
                return String(f.dropFirst("dashboard_".count).dropLast(".jsonl".count))
            }
        }
        return nil
    }

    /// 原会话接不上时，新会话带上的前情：最近几轮对话 + 对话跟进里登记的标题和下一步
    static func contextSummary(slot: String?, title: String, next: String?) -> String {
        var s = "这是接着一个之前在 Kiro Crew 里的对话继续做。原对话：「\(title)」"
        if let n = next, !n.isEmpty { s += "；上次停在：\(n)" }
        s += "。\n"
        if let slot {
            let rs = rows(transcript(slot)).filter { ($0.role == "user" || $0.role == "assistant") && !$0.content.isEmpty }.suffix(6)
            if !rs.isEmpty {
                s += "原对话最近几轮（节选）：\n"
                for r in rs {
                    var c = r.content
                    if let x = c.range(of: #"\[headless run cli:[0-9a-f]+\]\s*"#, options: .regularExpression) { c.removeSubrange(x) }
                    c = c.replacingOccurrences(of: "\n", with: " ")
                    s += (r.role == "user" ? "- 主人：" : "- AI：") + String(c.prefix(300)) + "\n"
                }
            }
        }
        return s
    }

    // MARK: 跑命令

    static func args(seedFile: String, slot: String?, cwd: String, trust: Bool) -> [String] {
        var a = ["chat", "--headless", "--message-file", seedFile, "--json", "--keep-open", "--timeout", String(turnTimeout)]
        if let slot { a += ["--continue-slot", slot] }   // 接着说：沿用会话自己的目录和审批方式，不能再带 --cwd
        else {
            a += ["--cwd", cwd]
            if trust { a += ["--approval-mode", "trust"] }
        }
        return a
    }

    /// 种子不能以 / 或 @ 开头（Kiro Crew 会当成命令）
    static func safeSeed(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.hasPrefix("/") || t.hasPrefix("@")) ? "请处理：" + t : t
    }

    /// 解析 --json 打出来的那一行
    static func parse(_ data: Data, code: Int32) -> CrewOut {
        var o = CrewOut(code: code)
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return o }
        o.status = (j["status"] as? String) ?? o.status
        o.slot = (j["slot"] as? String) ?? ""
        o.runId = (j["run_id"] as? String) ?? ""
        o.error = (j["error"] as? String) ?? ""
        if let c = (j["exit_code"] as? NSNumber)?.int32Value { o.code = c }
        for e in (j["ask_events"] as? [[String: Any]]) ?? [] {
            let k = (e["kind"] as? String) ?? "", t = ((e["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch k {
            case "approval": o.asks.append(t.isEmpty ? "要你批准一个工具调用" : "要你批准：\(t)")
            case "question": o.asks.append(t.isEmpty ? "要你回答一个问题" : "要你回答：\(t)")
            default: o.asks.append(t.isEmpty ? "要你选一个选项" : "要你选：\(String(t.suffix(120)))")
            }
        }
        return o
    }

    /// 给主人看的失败原因
    static func friendly(_ o: CrewOut, stderr: String) -> String {
        switch o.status {
        case "no_gateway": return "Kiro Crew 没在运行：先打开 Kiro Crew 应用再试"
        case "not_signed_in": return "Kiro Crew 还没登录：打开 Kiro Crew 登录后再试"
        case "timeout": return "超过 \(turnTimeout / 60) 分钟没做完，已停下；可以在 Kiro Crew 里打开看做到哪了"
        case "budget": return "超出额度上限，已停下"
        case "sandbox_refused": return "Kiro Crew 的沙箱不可用，没跑起来"
        case "interrupted": return "已取消"
        case "incomplete": return "没做完就停了，可以在 Kiro Crew 里打开看看"
        default:
            let e = o.error.isEmpty ? String(stderr.split(separator: "\n").filter { !$0.contains("WARNING") }.suffix(2).joined(separator: " ").prefix(200)) : String(o.error.prefix(200))
            return "Kiro Crew 报错" + (e.isEmpty ? "（退出码 \(o.code)）" : "：" + e)
        }
    }

    /// 跑一轮。slot 为空就新开会话；progress 在后台线程里回调（过程一句话、会话位置）
    static func turn(seed: String, slot: String?, cwd: String, trust: Bool,
                     progress: @escaping @Sendable (String, String) -> Void,
                     register: @escaping @Sendable (Process) -> Void) async -> CrewOut {
        guard let exe = exe() else { return CrewOut(error: notInstalled) }
        let text = safeSeed(seed)
        let dir = NSTemporaryDirectory() + "notchwork-crew"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = dir + "/" + UUID().uuidString + ".txt"
        guard (try? text.write(toFile: file, atomically: true, encoding: .utf8)) != nil else { return CrewOut(error: "没能写入临时文件") }
        defer { try? FileManager.default.removeItem(atPath: file) }

        if let s = slot, hasLoop(s) { return CrewOut(error: loopReason) }
        var target = slot
        var reopenedBefore = false
        // 界面里已经关掉的会话：先从历史里重新打开
        if let s = target, !openSlots().contains(s) {
            if await bg({ reopen(s) }) == nil { reopenedBefore = true }
        }
        let started = Date()
        let watch = CrewWatch(slot: target, seed: text, since: started, progress: progress)
        watch.start()
        var o = await runOnce(exe, args(seedFile: file, slot: target, cwd: cwd, trust: trust), cwd: cwd, register: register)
        // 会话不在了（刚好被关掉）：重新打开再试一次
        if let s = target, !reopenedBefore, o.status == "error", o.error.contains("404") || o.error.contains("slot_not_found") {
            if await bg({ reopen(s) }) == nil { o = await runOnce(exe, args(seedFile: file, slot: s, cwd: cwd, trust: trust), cwd: cwd, register: register) }
        }
        watch.stop()
        if o.slot.isEmpty { o.slot = target ?? watch.slot ?? "" }
        target = o.slot.isEmpty ? nil : o.slot
        if let s = target {
            let rs = rows(transcript(s))
            o.answer = answer(in: rs, runId: o.runId)
            // 没顺利跑完时命令行会把会话关掉：重新打开，主人在 Kiro Crew 侧栏里还能找到它
            if o.status != "done", o.status != "no_gateway", o.status != "not_signed_in", !openSlots().contains(s) { _ = await bg({ reopen(s) }) }
        }
        return o
    }

    static func bg<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: work()) } }
    }

    private static func runOnce(_ exe: String, _ a: [String], cwd: String, register: @escaping @Sendable (Process) -> Void) async -> CrewOut {
        // 外面再留 3 分钟兜底：命令行自己到点会停好会话，兜底只防它卡死
        let r = await ActionProc.run(exe, a, cwd: cwd, env: cleanEnv(exe), timeout: TimeInterval(turnTimeout + 180), register: register)
        var o = parse(r.out, code: r.code)
        let err = String(decoding: r.err, as: UTF8.self)
        if r.timedOut { o.status = "timeout" }
        if o.status != "done" && o.status != "asked" { o.error = friendly(o, stderr: err) }
        return o
    }

    /// 子进程环境：统一的 PATH，去掉 Python 相关变量（kirocrew 自己的启动脚本也会去掉）
    static func cleanEnv(_ exe: String) -> [String: String] {
        var e = ActionProc.env(forExe: exe)
        e.removeValue(forKey: "PYTHONPATH"); e.removeValue(forKey: "PYTHONHOME")
        return e
    }

    // MARK: 重新打开、在界面里打开

    /// 调 Kiro Crew 本机接口（就是它自己界面用的那些）。凭证用 kirocrew token 现取一个两分钟有效的，用完即弃，不落盘、不打日志。
    /// 成功返回 nil，否则返回原因
    static func api(_ method: String, _ path: String, _ body: [String: Any]) -> String? {
        guard let exe = exe() else { return notInstalled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["token", "--ttl", "2m"]
        p.environment = cleanEnv(exe)
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        do { try p.run() } catch { return "kirocrew 起不来" }
        let killer = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); killer.cancel()
        let link = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).last { $0.hasPrefix("http://localhost") || $0.hasPrefix("http://127.0.0.1") }
        guard let link, let comps = URLComponents(string: link), let token = comps.queryItems?.first(where: { $0.name == "token" })?.value,
              let host = comps.host, let port = comps.port else { return "Kiro Crew 没在运行" }
        var u = URLComponents()
        u.scheme = "http"; u.host = host; u.port = port
        u.percentEncodedPath = path
        u.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = u.url else { return "地址不对" }
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var code = 0 }
        let b = Box()
        URLSession.shared.dataTask(with: req) { _, r, _ in
            b.code = (r as? HTTPURLResponse)?.statusCode ?? 0
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 65)
        if b.code == 200 { return nil }
        return b.code == 0 ? "Kiro Crew 没响应" : "Kiro Crew 没接受（\(b.code)）"
    }

    static func slotPath(_ slot: String, _ tail: String) -> String? {
        guard slot.range(of: #"^[A-Za-z0-9_.:\-]{1,128}$"#, options: .regularExpression) != nil else { return nil }
        return "/api/chat/slots/" + (slot.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_.-"))) ?? slot) + tail
    }

    /// 把一个在界面里关掉的会话从历史里重新打开（就是 Kiro Crew「历史 → 打开」用的那个接口）
    @discardableResult
    static func reopen(_ slot: String) -> String? {
        guard let p = slotPath(slot, "/resume") else { return "会话位置不合法" }
        return api("POST", p, [:])
    }

    /// 给桌宠新开的会话起名：命令行开的会话默认叫「headless 时间」，在 Kiro Crew 侧栏里认不出来，改成要办的事
    @discardableResult
    static func rename(_ slot: String, _ title: String) -> String? {
        guard let p = slotPath(slot, "/title") else { return "会话位置不合法" }
        let t = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return api("PATCH", p, ["title": String(t.prefix(40))])
    }

    static func title(forTask t: String) -> String { "桌宠：" + t }

    /// 在 Kiro Crew 桌面应用里打开这个会话
    static func open(_ slot: String) {
        if !slot.isEmpty, let url = URL(string: "kirocrew://chat?sid=" + (slot.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "._:-"))) ?? slot)) {
            NSWorkspace.shared.open(url)
        } else if let u = URL(string: "kirocrew://") { NSWorkspace.shared.open(u) }
    }

    /// Kiro Crew 最近用过的项目目录（新开会话时给几个快捷选项）
    static func recentProjects() -> [String] {
        guard let d = FileManager.default.contents(atPath: home + "/recent_projects.json"),
              let l = try? JSONSerialization.jsonObject(with: d) as? [String] else { return [] }
        var isDir: ObjCBool = false
        return l.filter { !$0.hasPrefix("/private/tmp") && !$0.hasPrefix("/tmp") && FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }
    }
}

/// 跑的时候每 2 秒看一眼会话记录，把「在做什么」报出去
final class CrewWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var _slot: String?
    var slot: String? { lock.lock(); defer { lock.unlock() }; return _slot }
    private let seed: String, since: Date
    private let progress: @Sendable (String, String) -> Void
    /// 开跑时会话记录里已有几行（记录文件可能被整个重写，所以按行数算，不按字节）
    private var baseline = 0
    private var stopped = false
    private var last = ""

    init(slot: String?, seed: String, since: Date, progress: @escaping @Sendable (String, String) -> Void) {
        _slot = slot; self.seed = seed; self.since = since; self.progress = progress
        if let s = slot { baseline = CrewCLI.rows(CrewCLI.transcript(s)).count }
    }
    func start() { tick() }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    private func tick() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock(); let st = stopped; var s = _slot; lock.unlock()
            if st { return }
            if s == nil, let f = CrewCLI.findNewSlot(seed: seed, since: since) { s = f; lock.lock(); _slot = f; lock.unlock() }
            if let s {
                let p = CrewCLI.progress(Array(CrewCLI.rows(CrewCLI.transcript(s)).dropFirst(baseline)))
                if !p.isEmpty, p != last { last = p; progress(p, s) }
                else if last.isEmpty { last = " "; progress("", s) }
            }
            tick()
        }
    }
}

// MARK: - 桌宠里新开的 Kiro Crew 会话

struct CrewTurn: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var sent: String
    var phase: String = "running"    // running / done / asked / failed
    var answer: String = ""
    var error: String = ""
    var asks: [String] = []
    var at = Date()
}

struct CrewRun: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var task: String
    var cwd: String
    var trust: Bool
    var slot: String = ""
    var turns: [CrewTurn] = []
    var progress: String = ""
    var at = Date()
    var last: CrewTurn? { turns.last }
    var running: Bool { last?.phase == "running" }
}

@MainActor
final class CrewStore: ObservableObject {
    static let shared = CrewStore()
    static let trustKey = "crewTrust"
    static let defaultsKey = "crewRuns"
    @Published private(set) var runs: [CrewRun] = []
    private var procs: [String: Process] = [:]
    private var cancelled: Set<String> = []

    /// 工具审批：默认自动批准（主人自己在桌宠里发的，Kiro Crew 留审计）；设置里可以关
    static var trust: Bool { UserDefaults.standard.object(forKey: trustKey) as? Bool ?? true }

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.defaultsKey), var l = try? JSONDecoder().decode([CrewRun].self, from: d) {
            // 重启后不会还有在跑的：标成中断
            for i in l.indices where l[i].running {
                l[i].turns[l[i].turns.count - 1].phase = "failed"
                l[i].turns[l[i].turns.count - 1].error = "桌宠重启了，这一轮没看到结果；可以在 Kiro Crew 里打开看"
            }
            runs = l
        }
    }
    func setDemo(_ l: [CrewRun]) { runs = l }
    private func persist() {
        if let d = try? JSONEncoder().encode(Array(runs.prefix(20))) { UserDefaults.standard.set(d, forKey: Self.defaultsKey) }
    }
    var runningCount: Int { runs.filter { $0.running }.count }

    private func update(_ id: String, _ f: (inout CrewRun) -> Void) {
        guard let i = runs.firstIndex(where: { $0.id == id }) else { return }
        f(&runs[i]); persist()
    }

    /// 新开一个会话
    @discardableResult
    func start(task: String, cwd: String) -> String? {
        let t = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "先写要办的事" }
        var isDir: ObjCBool = false
        guard cwd.hasPrefix("/"), FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else { return "项目目录不存在，要写完整路径" }
        guard CrewCLI.installed else { return CrewCLI.notInstalled }
        let r = CrewRun(task: t, cwd: cwd, trust: Self.trust, turns: [CrewTurn(sent: t)])
        runs.insert(r, at: 0); persist()
        go(r.id, seed: t, slot: nil, cwd: cwd, trust: r.trust)
        return nil
    }

    /// 在同一个会话里接着说
    func reply(_ id: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let r = runs.first(where: { $0.id == id }), !r.running else { return }
        update(id) { $0.turns.append(CrewTurn(sent: t)); $0.progress = ""; $0.at = Date() }
        go(id, seed: t, slot: r.slot.isEmpty ? nil : r.slot, cwd: r.cwd, trust: r.trust)
    }

    private func go(_ id: String, seed: String, slot: String?, cwd: String, trust: Bool) {
        cancelled.remove(id)
        Task {
            let o = await CrewCLI.turn(seed: seed, slot: slot, cwd: cwd, trust: trust, progress: { p, s in
                Task { @MainActor in CrewStore.shared.update(id) { r in if !p.isEmpty { r.progress = p }; if r.slot.isEmpty { r.slot = s } } }
            }, register: { p in Task { @MainActor in CrewStore.shared.procs[id] = p } })
            self.procs[id] = nil
            if slot == nil, !o.slot.isEmpty {
                let s = o.slot, t = CrewCLI.title(forTask: seed)
                _ = await CrewCLI.bg { CrewCLI.rename(s, t) }
            }
            let wasCancelled = self.cancelled.remove(id) != nil
            self.update(id) { r in
                if !o.slot.isEmpty { r.slot = o.slot }
                r.progress = ""
                var t = r.turns.last ?? CrewTurn(sent: seed)
                t.answer = o.answer; t.asks = o.asks; t.at = Date()
                if wasCancelled { t.phase = "failed"; t.error = "已取消" }
                else if o.status == "done" { t.phase = "done"; if o.answer.isEmpty { t.answer = "（做完了，没有文字回复）" } }
                else if o.status == "asked" { t.phase = "asked" }
                else { t.phase = "failed"; t.error = o.error }
                r.turns[r.turns.count - 1] = t
            }
            if let r = self.runs.first(where: { $0.id == id }), let t = r.last {
                let title = String(r.task.prefix(30))
                switch t.phase {
                case "done": ActionStore.shared.notify("🐉 Kiro Crew：" + title, String(t.answer.prefix(140)))
                case "asked": ActionStore.shared.notify("🐉 Kiro Crew 要你处理：" + title, t.asks.first ?? "去 Kiro Crew 里看")
                default: break
                }
            }
        }
    }

    /// 取消：发中断信号，命令行会把这一轮停下、关好会话（之后会重新打开）
    func cancel(_ id: String) {
        guard let p = procs[id] else { return }
        cancelled.insert(id)
        p.interrupt()
    }

    func remove(_ id: String) {
        guard let r = runs.first(where: { $0.id == id }), !r.running else { return }
        runs.removeAll { $0.id == id }; persist()
    }
}
