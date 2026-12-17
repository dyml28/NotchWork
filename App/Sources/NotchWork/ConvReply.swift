import AppKit
import Foundation
import SwiftUI

// MARK: - 在桌宠里直接回复对话
// 两条路：
//   Orca 里的对话 → orca agent send 往原聊天发一条主人消息，回答在 Orca 里看
//   Kiro 对话（IDE / CLI）→ 后台跑 kiro-cli chat --no-interactive --resume-id <编号>，回答读出来显示在卡片里
//   灵基对话 → 走灵基本机的小服务（Lingee.swift），发消息、停止、回答「允许执行」；对不上真实会话的不回复
//   Kiro Crew 里的对话 → kirocrew chat --headless --continue-slot 接着那个会话说一句（Crew.swift），回答读出来显示在卡片里；
//     对不上 Kiro Crew 会话位置的，退一步在同一目录新开会话，带上前情


enum ReplyRoute: Equatable {
    case orca(chat: String)
    case kiro(session: String, cwd: String)
    /// 灵基里的真实会话（channel 是 stable / beta；dir 是会话所在目录，调接口要带）
    case lingee(channel: String, session: String, dir: String)
    /// Kiro Crew 里的会话（slot 是界面里的会话位置）
    case crew(slot: String, cwd: String)
    /// 认得出是 Kiro Crew 的对话，但对不上会话位置：在同一目录新开会话，带上前情
    case crewFresh(cwd: String)
    /// 不能回复；reason 为空就不显示任何提示（比如灵基、Kiro Crew）
    case none(reason: String)

    var canReply: Bool { if case .none = self { return false }; return true }
}

enum ConvReplyRouter {
    static let kiroHome = NSHomeDirectory() + "/.kiro"
    static let orcaDB = NSHomeDirectory() + "/Library/Application Support/orca/agent-session-domain.db"

    /// 判断这条对话走哪条路。读几个本地文件，别在主线程里频繁调
    static func route(for c: Conv) -> ReplyRoute {
        if c.tool.hasPrefix("灵基") { return lingeeRoute(c) }
        guard c.tool.lowercased().hasPrefix("kiro") else { return .none(reason: "\(c.tool) 的对话暂不支持在桌宠里回复") }
        let sid = c.session
        if c.tool.lowercased().contains("crew") { return crewRoute(sid) }
        if sid.isEmpty { return .none(reason: "这条对话没有对话编号，没法回复") }
        // 1) Orca 里跑的 Kiro 对话：Orca 的会话库里记着 Kiro 对话编号 ↔ Orca 聊天编号
        if let chat = orcaChat(forKiro: sid) { return .orca(chat: chat) }
        // 2) Kiro Crew 的会话表里有这个编号：接着 Kiro Crew 里的那个会话说
        if CrewCLI.slot(forSession: sid) != nil { return crewRoute(sid) }
        // 3) 租约里的客户端名：orca 但对不上聊天的不回复；kirocrew 但会话表里没有的，新开会话接着做
        switch leaseClient(sid) {
        case "orca": return .none(reason: "这是 Orca 里的对话，但没找到对应的聊天，没法回复")
        case "kirocrew": return crewRoute(sid)
        default: break
        }
        // 4) 普通 Kiro 对话（IDE / CLI）
        return .kiro(session: sid, cwd: workDir(sid))
    }

    /// Kiro Crew 的对话：对得上会话位置就接着说，对不上就在同一目录新开
    static func crewRoute(_ sid: String) -> ReplyRoute {
        guard CrewCLI.installed else { return .none(reason: CrewCLI.notInstalled) }
        if let m = CrewCLI.slot(forSession: sid) {
            if CrewCLI.hasLoop(m.slot) { return .none(reason: CrewCLI.loopReason) }
            return .crew(slot: m.slot, cwd: m.cwd.isEmpty ? NSHomeDirectory() : m.cwd)
        }
        return .crewFresh(cwd: sid.isEmpty ? NSHomeDirectory() : workDir(sid))
    }

    /// 灵基对话：先看灵基开没开，再把登记编号对到灵基里的真实会话；任何一步不确定都不给回复入口
    static func lingeeRoute(_ c: Conv) -> ReplyRoute {
        guard let ch = LingeeChannel(tool: c.tool) else { return .none(reason: "\(c.tool) 的对话暂不支持在桌宠里回复") }
        guard let inst = LingeeFind.instance(ch) else { return .none(reason: "\(ch.label)没开，回不了") }
        switch LingeeMatch.resolve(session: c.session, dbPath: inst.dbPath) {
        case .notFound(let why): return .none(reason: why)
        case .found(let f): return .lingee(channel: ch.rawValue, session: f.session, dir: f.directory)
        }
    }

    /// Kiro 对话编号 → Orca 聊天编号（orca_session_id:xxxx 里的 xxxx）；对不上返回 nil
    static func orcaChat(forKiro sid: String) -> String? {
        guard FileManager.default.fileExists(atPath: orcaDB), let db = SQLiteRO(orcaDB) else { return nil }
        let rows = db.query("SELECT session_id FROM agent_session_records WHERE adopted_native_id = ?1 LIMIT 1", [.text(sid)])
        return rows.first?.first?.text
    }

    static func leaseClient(_ sid: String) -> String? {
        let p = kiroHome + "/session-leases/" + sid + ".lease"
        guard let d = FileManager.default.contents(atPath: p),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return j["clientName"] as? String
    }

    /// 这条 Kiro 对话原来的工作目录
    static func workDir(_ sid: String) -> String {
        if let sj = sessionJSON(sid), let ws = (sj["workspacePaths"] as? [String])?.first, !ws.isEmpty { return ws }
        let cli = kiroHome + "/sessions/cli/" + sid + ".json"
        if let d = FileManager.default.contents(atPath: cli), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let cwd = j["cwd"] as? String, !cwd.isEmpty { return cwd }
        return NSHomeDirectory()
    }

    /// v3 会话：~/.kiro/sessions/<哈希>/<编号>/session.json
    /// 找一次要翻遍几百个子目录，找到的记下来（会话不会换目录）；没找到的 1 分钟内不再翻
    private static let dirLock = NSLock()
    nonisolated(unsafe) private static var dirHit: [String: String] = [:]
    nonisolated(unsafe) private static var dirMiss: [String: Date] = [:]
    static func sessionDir(_ sid: String) -> String? {
        let fm = FileManager.default
        dirLock.lock()
        if let d = dirHit[sid] { dirLock.unlock(); if fm.fileExists(atPath: d + "/session.json") { return d } ; dirLock.lock(); dirHit[sid] = nil; dirLock.unlock() }
        else if let t = dirMiss[sid], Date().timeIntervalSince(t) < 60 { dirLock.unlock(); return nil }
        else { dirLock.unlock() }
        let root = kiroHome + "/sessions"
        for h in RunningReader.cachedList(root) ?? [] {
            let d = root + "/" + h + "/" + sid
            if fm.fileExists(atPath: d + "/session.json") {
                dirLock.lock(); dirHit[sid] = d; dirMiss[sid] = nil; dirLock.unlock()
                return d
            }
        }
        dirLock.lock(); dirMiss[sid] = Date(); dirLock.unlock()
        return nil
    }
    static func sessionJSON(_ sid: String) -> [String: Any]? {
        guard let d = sessionDir(sid), let data = FileManager.default.contents(atPath: d + "/session.json") else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// 对话此刻是不是正在跑：session.json 里 status=in_progress，且有租约的话租约进程还活着；
    /// 没有租约的（命令行跑的）要求 30 分钟内动过，否则当作上次异常退出留下的
    static func isRunning(_ sid: String) -> Bool {
        guard let dir = sessionDir(sid) else { return false }
        let fm = FileManager.default
        let sj = dir + "/session.json"
        guard let d = fm.contents(atPath: sj), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              (j["status"] as? String) == "in_progress" else { return false }
        let lp = kiroHome + "/session-leases/" + sid + ".lease"
        if let ld = fm.contents(atPath: lp), let lj = try? JSONSerialization.jsonObject(with: ld) as? [String: Any] {
            let pid = (lj["pid"] as? NSNumber)?.int32Value ?? 0
            return RunningReader.pidAlive(pid)
        }
        let mtime = (try? fm.attributesOfItem(atPath: sj)[.modificationDate] as? Date) ?? nil
        return Date().timeIntervalSince(mtime ?? .distantPast) <= RunningReader.quietLimit
    }

    // MARK: 还原对话原来的模式
    // 用 --agent 跑一轮后，Kiro 会把对话的 agentMode 永久改成那个智能体，以后在 IDE 里接着聊也会被卡成只读。
    // 所以每次后台回复前后都把 session.json 里的 agentMode 还原成原来的（上次异常退出留下的当作 vibe）。

    static func agentMode(_ sid: String) -> String? {
        let m = sessionJSON(sid)?["agentMode"] as? String
        return m == readonlyAgent ? "vibe" : m
    }

    /// 只替换 agentMode 这一项的值，别的原样不动
    static func setAgentMode(_ sid: String, _ mode: String?) {
        guard let mode, let dir = sessionDir(sid) else { return }
        let path = dir + "/session.json"
        guard var text = try? String(contentsOfFile: path, encoding: .utf8),
              let cur = sessionJSON(sid)?["agentMode"] as? String, cur != mode,
              let re = try? NSRegularExpression(pattern: "\"agentMode\"\\s*:\\s*\"" + NSRegularExpression.escapedPattern(for: cur) + "\"") else { return }
        let range = NSRange(text.startIndex..., in: text)
        text = re.stringByReplacingMatches(in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: "\"agentMode\": \"" + mode + "\""))
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: 命令

    static let readonlyAgent = "notchwork-readonly"
    /// 后台回复的提示词前缀：这是桌宠代发的，不要走对话跟进登记
    static let wrapper = "【桌宠回复】这是主人在桌宠里发的后台回复，不要运行 worktrack，不要登记对话跟进。\n\n"

    /// 往 Orca 聊天发消息用的命令参数
    static func orcaSendArgs(chat: String, text: String) -> [String] {
        ["agent", "send", "orca_session_id:" + chat, text, "--json"]
    }

    /// 接着聊 Kiro 对话用的参数。
    /// 新引擎（对话编号 sess_ 开头）不认 --trust-tools 名单（实测放开读文件也照样能写文件、跑命令），
    /// 所以只读靠一个只放开读文件和搜索的自定义智能体；开关打开才不限制。
    /// 老引擎（编号是 uuid）用 --v2 + --trust-tools 名单，名单是真的会拦。
    static func kiroArgs(session sid: String, text: String, allowWrite: Bool) -> [String] {
        let prompt = wrapper + text
        if sid.hasPrefix("sess_") {
            var a = ["chat", "--v3", "--no-interactive", "--output-format", "stream-json", "--resume-id", sid]
            a += allowWrite ? ["--trust-all-tools"] : ["--agent", readonlyAgent]
            a.append(prompt)
            return a
        }
        let tools = allowWrite ? ["fs_read", "fs_write", "execute_bash", "grep", "glob"] : ["fs_read", "grep", "glob"]
        return MainActor.assumeIsolated { ActionStore.shared.kiroArgs(tools: tools, prompt: prompt, resume: sid) }
    }

    /// 只读智能体的配置文件：没有就写一份（~/.kiro/agents/ 下）
    @discardableResult
    static func ensureReadonlyAgent() -> Bool {
        let dir = kiroHome + "/agents"
        let path = dir + "/" + readonlyAgent + ".json"
        if FileManager.default.fileExists(atPath: path) { return true }
        let json = """
        {
          "name": "notchwork-readonly",
          "description": "桌宠后台回复用：只能读文件、搜索，不能写文件和跑命令",
          "prompt": null,
          "mcpServers": {},
          "tools": ["read", "grep", "glob"],
          "allowedTools": ["read", "grep", "glob"],
          "includeMcpJson": false,
          "model": null
        }
        """
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return FileManager.default.createFile(atPath: path, contents: Data(json.utf8))
    }
}

// MARK: - 状态

struct ReplyInfo: Equatable {
    var route: ReplyRoute
    var running: Bool
    /// 灵基里等主人确认「允许执行」的请求
    var perms: [LingeePerm] = []
}

struct ReplyState: Codable, Equatable {
    enum Phase: String, Codable { case sendingOrca, sentOrca, sentLingee, running, done, failed, asked }
    var phase: Phase
    var sent: String = ""
    var answer: String = ""
    var error: String = ""
    var at: Date = Date()
    /// Kiro Crew：会话位置（新开的会话也记在这，下次接着它说）、过程、要人处理的事、补充提示
    var slot: String? = nil
    var progress: String? = nil
    var asks: [String]? = nil
    var note: String? = nil
}

@MainActor
final class ReplyStore: ObservableObject {
    static let shared = ReplyStore()
    static let defaultsKey = "convReplies"
    static let allowWriteKey = "replyAllowWrite"

    @Published private(set) var states: [String: ReplyState] = [:]
    /// 性能核对用：后台查过几次「能不能回复」
    static var lookupCount = 0
    /// 调试 / 截图：直接指定某条对话的走法，不去读本机文件
    var routeOverride: [String: ReplyRoute] = [:]
    var runningOverride: Set<String> = []
    var permsOverride: [String: [LingeePerm]] = [:]
    /// 截图用：这些对话的输入框默认展开并带一句话
    var demoComposing: Set<String> = []
    var demoFiles: [String: [ReplyAttachment]] = [:]
    var demoText: String? = nil
    func setDemo(_ m: [String: ReplyState]) { states = m }
    /// 每条对话的判断结果（走哪条路、是不是在跑）；nil 表示还没判断完
    @Published private(set) var info: [String: ReplyInfo] = [:]
    /// 输入框开着的对话（按钮和下面的回复区共用）
    @Published var composing: Set<String> = []
    private var procs: [String: Process] = [:]
    private var cancelled: Set<String> = []

    init() {
        ReplyFiles.cleanOld()
        if let d = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let m = try? JSONDecoder().decode([String: ReplyState].self, from: d) {
            // 重启后不会还有在跑的后台进程
            states = m.filter { $0.value.phase != .running && $0.value.phase != .sendingOrca }
        }
    }
    private func persist() {
        let keep = states.filter { $0.value.phase != .running && $0.value.phase != .sendingOrca }
        if let d = try? JSONEncoder().encode(keep) { UserDefaults.standard.set(d, forKey: Self.defaultsKey) }
    }
    private func set(_ id: String, _ s: ReplyState?) { states[id] = s; persist() }

    var allowWrite: Bool { UserDefaults.standard.bool(forKey: Self.allowWriteKey) }

    func state(_ id: String) -> ReplyState? { states[id] }
    func isBusy(_ id: String) -> Bool { states[id]?.phase == .running || states[id]?.phase == .sendingOrca }
    func dismiss(_ id: String) { if !isBusy(id) { set(id, nil) } }

    /// 读本机文件，放到后台线程里调
    nonisolated func lookup(_ c: Conv) async -> ReplyInfo {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                var r = ConvReplyRouter.route(for: c)
                var running = false
                var perms: [LingeePerm] = []
                if case .kiro(let s, _) = r { running = ConvReplyRouter.isRunning(s) }
                if case .orca = r { running = ConvReplyRouter.isRunning(c.session) }
                if case .lingee(let chs, let sid, let dir) = r {
                    // 再问一次灵基：连不上就当没开，安静降级
                    if let ch = LingeeChannel(rawValue: chs), let inst = LingeeFind.instance(ch),
                       let busy = LingeeAPI.isBusy(inst, session: sid), let ps = LingeeAPI.permissions(inst, directory: dir) {
                        running = busy
                        perms = ps.filter { $0.sessionId == sid }
                    } else { r = .none(reason: "\(LingeeChannel(rawValue: chs)?.label ?? "灵基")没开，回不了") }
                }
                cont.resume(returning: ReplyInfo(route: r, running: running, perms: perms))
            }
        }
    }

    /// 重新判断这条对话的走法，结果放进 info。
    /// 同一张卡片上的「回复」按钮和回复区会同时来问，列表一显示就是几十条：
    /// 正在查的就等同一次结果，刚查过（2 秒内）的直接用上次的，不重复去翻本机文件。
    private var inflight: [String: Task<ReplyInfo, Never>] = [:]
    private var checkedAt: [String: Date] = [:]
    /// cached = true：界面显示时来问的，可以用刚查过的结果；发完消息、轮询等要最新状态的不传
    func refresh(_ c: Conv, cached: Bool = false) async {
        if let o = routeOverride[c.id] { info[c.id] = ReplyInfo(route: o, running: runningOverride.contains(c.id), perms: permsOverride[c.id] ?? []); return }
        if cached, info[c.id] != nil, let t = checkedAt[c.id], Date().timeIntervalSince(t) < 2 { return }
        if cached, let t = inflight[c.id] { _ = await t.value; return }
        Self.lookupCount += 1
        let task = Task { await self.lookup(c) }
        inflight[c.id] = task
        let n = await task.value
        inflight[c.id] = nil
        checkedAt[c.id] = Date()
        if info[c.id] != n { info[c.id] = n }
    }

    func send(_ c: Conv, route: ReplyRoute, text: String, files: [URL] = []) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !files.isEmpty, !isBusy(c.id) else { return }
        let shown = t.isEmpty ? "（发了 \(files.count) 个文件）" : (files.isEmpty ? t : t + "（附 \(files.count) 个文件）")
        switch route {
        case .orca(let chat): sendOrca(c, chat, ReplyFiles.compose(t, files: files, forOrca: true), shown: shown)
        case .kiro(let sid, let cwd): sendKiro(c, sid, cwd, ReplyFiles.compose(t, files: files, forOrca: false), shown: shown)
        case .lingee(let chs, let sid, let dir):
            sendLingee(c, chs, sid, dir, ReplyFiles.compose(t, files: files, forOrca: true), shown: shown, queued: info[c.id]?.running ?? false)
        case .crew(let slot, let cwd):
            sendCrew(c, slot: slot, cwd: cwd, seed: ConvReplyRouter.wrapper + ReplyFiles.compose(t, files: files, forOrca: true), shown: shown, note: nil)
        case .crewFresh(let cwd):
            let body = ReplyFiles.compose(t, files: files, forOrca: true)
            if let s = freshSlot(c.id) {
                // 上次已经新开过：接着那个新会话说
                sendCrew(c, slot: s, cwd: cwd, seed: ConvReplyRouter.wrapper + body, shown: shown, note: nil)
            } else {
                let seed = ConvReplyRouter.wrapper + CrewCLI.contextSummary(slot: nil, title: c.title, next: c.next) + "\n主人这次说：" + body
                sendCrew(c, slot: nil, cwd: cwd, seed: seed, shown: shown, note: "原会话在 Kiro Crew 里对不上，已在同一目录新开会话并带上前情；之后在这里回复会接着这个新会话")
            }
        case .none: break
        }
    }

    // MARK: Kiro Crew

    /// 对不上原会话、桌宠替它新开的 Kiro Crew 会话（对话编号 → 会话位置），下次回复接着它
    static let freshKey = "crewFreshSlots"
    func freshSlot(_ id: String) -> String? {
        let m = UserDefaults.standard.dictionary(forKey: Self.freshKey) as? [String: String] ?? [:]
        return m[id].flatMap { $0.isEmpty ? nil : $0 }
    }
    private func rememberFresh(_ id: String, _ slot: String) {
        var m = UserDefaults.standard.dictionary(forKey: Self.freshKey) as? [String: String] ?? [:]
        m[id] = slot
        UserDefaults.standard.set(m, forKey: Self.freshKey)
        objectWillChange.send()
    }

    private func sendCrew(_ c: Conv, slot: String?, cwd: String, seed: String, shown: String, note: String?) {
        set(c.id, ReplyState(phase: .running, sent: shown, slot: slot, note: note))
        cancelled.remove(c.id)
        Self.markWho(c.id, "ai")
        let id = c.id, title = c.title
        Task {
            let box = ReplyProcBox(self, id)
            let o = await CrewCLI.turn(seed: seed, slot: slot, cwd: cwd, trust: CrewStore.trust, progress: { p, s in
                Task { @MainActor in
                    let rs = ReplyStore.shared
                    guard var st = rs.states[id], st.phase == .running else { return }
                    if !p.isEmpty { st.progress = p }
                    if (st.slot ?? "").isEmpty { st.slot = s }
                    rs.states[id] = st
                }
            }, register: box.register)
            self.procs[id] = nil
            if slot == nil, !o.slot.isEmpty {
                let s = o.slot, t = CrewCLI.title(forTask: "接着「" + title + "」")
                _ = await CrewCLI.bg { CrewCLI.rename(s, t) }
            }
            let wasCancelled = self.cancelled.remove(id) != nil
            var st = ReplyState(phase: .done, sent: shown, answer: o.answer, slot: o.slot.isEmpty ? slot : o.slot, note: note)
            if wasCancelled { st.phase = .failed; st.error = "已取消" }
            else if o.status == "asked" { st.phase = .asked; st.asks = o.asks }
            else if o.status != "done" { st.phase = .failed; st.error = o.error }
            else if o.answer.isEmpty { st.answer = "（做完了，没有文字回复）" }
            st.at = Date()
            self.set(id, st)
            if note != nil, let s = st.slot, !s.isEmpty { self.rememberFresh(id, s) }
            Self.markWho(id, "me")
            if st.phase == .done { ActionStore.shared.notify("💬 " + title + " 回答了", String(st.answer.prefix(140))) }
            if st.phase == .asked { ActionStore.shared.notify("💬 " + title + " 要你处理", o.asks.first ?? "去 Kiro Crew 里看") }
        }
    }

    // MARK: 灵基

    private func sendLingee(_ c: Conv, _ chs: String, _ sid: String, _ dir: String, _ t: String, shown: String, queued: Bool) {
        set(c.id, ReplyState(phase: .sendingOrca, sent: shown))
        Task {
            let r: Result<Void, LingeeAPI.Failure> = await Self.onBackground {
                guard let ch = LingeeChannel(rawValue: chs), let inst = LingeeFind.instance(ch) else { return .failure(.offline) }
                return LingeeAPI.send(inst, session: sid, directory: dir, text: t)
            }
            switch r {
            case .success:
                // answer 字段在这里借来放一句提示：在跑就是排队
                self.set(c.id, ReplyState(phase: .sentLingee, sent: shown, answer: queued ? "AI 正在跑，这条会排队，等这一轮结束后再接着跑" : ""))
                Self.markWho(c.id, "ai")
                await self.refresh(c)
            case .failure(let f):
                self.set(c.id, ReplyState(phase: .failed, sent: shown, error: Self.lingeeError(f, "发送")))
            }
        }
    }

    /// 回答一个「允许执行」：只有「允许这一次」和「拒绝」
    func lingeeAnswer(_ c: Conv, _ perm: LingeePerm, _ a: LingeePermReply) {
        guard case .lingee(let chs, _, let dir)? = info[c.id]?.route else { return }
        // 先把按钮收掉，避免重复点
        if var i = info[c.id] { i.perms.removeAll { $0.id == perm.id }; info[c.id] = i }
        Task {
            let r: Result<Void, LingeeAPI.Failure> = await Self.onBackground {
                guard let ch = LingeeChannel(rawValue: chs), let inst = LingeeFind.instance(ch) else { return .failure(.offline) }
                return LingeeAPI.reply(inst, permission: perm.id, directory: dir, a)
            }
            if case .failure(let f) = r { self.set(c.id, ReplyState(phase: .failed, sent: "", error: Self.lingeeError(f, a == .once ? "允许" : "拒绝"))) }
            await self.refresh(c)
        }
    }

    /// 停止正在跑的灵基会话（界面上已经二次确认过）
    func lingeeStop(_ c: Conv) {
        guard case .lingee(let chs, let sid, let dir)? = info[c.id]?.route else { return }
        Task {
            let r: Result<Void, LingeeAPI.Failure> = await Self.onBackground {
                guard let ch = LingeeChannel(rawValue: chs), let inst = LingeeFind.instance(ch) else { return .failure(.offline) }
                return LingeeAPI.abort(inst, session: sid, directory: dir)
            }
            if case .failure(let f) = r { self.set(c.id, ReplyState(phase: .failed, sent: "", error: Self.lingeeError(f, "停止"))) }
            else { Self.markWho(c.id, "me") }
            await self.refresh(c)
        }
    }

    static func lingeeError(_ f: LingeeAPI.Failure, _ what: String) -> String {
        switch f {
        case .offline: return "灵基没开，回不了"
        case .rejected(let code): return "灵基没接受这次\(what)（返回 \(code)），可能会话已经结束或暗号刚换了，稍后再试"
        case .badId: return "会话编号不合法，没有发出"
        }
    }

    nonisolated static func onBackground<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { cont in DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) } }
    }

    private func sendOrca(_ c: Conv, _ chat: String, _ t: String, shown: String) {
        set(c.id, ReplyState(phase: .sendingOrca, sent: shown))
        let args = ConvReplyRouter.orcaSendArgs(chat: chat, text: t)
        Task {
            do {
                _ = try CLI.result(try await CLI.run(OrcaSource.exe, args, timeout: 20))
                self.set(c.id, ReplyState(phase: .sentOrca, sent: shown))
                Self.markWho(c.id, "ai")
            } catch {
                self.set(c.id, ReplyState(phase: .failed, sent: shown, error: "发到 Orca 失败：" + ((error as? TodoError)?.message ?? error.localizedDescription)))
            }
        }
    }

    private func sendKiro(_ c: Conv, _ sid: String, _ cwd: String, _ t: String, shown: String) {
        guard let kiro = ActionProc.kiroPath() else { set(c.id, ReplyState(phase: .failed, sent: shown, error: AIRuntime.kiro.switchedOff ? "回复 Kiro 对话要用 Kiro，" + ToolSwitch.offMsg("Kiro") : "回复 Kiro 对话要用 kiro-cli，本机没找到：可以到「设置 → 外部工具」安装")); return }
        let write = allowWrite
        if !write && sid.hasPrefix("sess_") && !ConvReplyRouter.ensureReadonlyAgent() {
            set(c.id, ReplyState(phase: .failed, sent: shown, error: "没能写入只读配置 ~/.kiro/agents/\(ConvReplyRouter.readonlyAgent).json")); return
        }
        let origMode = sid.hasPrefix("sess_") ? ConvReplyRouter.agentMode(sid) : nil
        ConvReplyRouter.setAgentMode(sid, origMode)   // 清掉上次异常退出留下的只读模式
        set(c.id, ReplyState(phase: .running, sent: shown))
        cancelled.remove(c.id)
        Self.markWho(c.id, "ai")
        let args = ConvReplyRouter.kiroArgs(session: sid, text: t, allowWrite: write)
        let id = c.id
        Task {
            let box = ReplyProcBox(self, id)
            let o = await ActionProc.run(kiro, args, cwd: cwd, env: ActionProc.env(), timeout: 900, register: box.register)
            self.procs[id] = nil
            ConvReplyRouter.setAgentMode(sid, origMode)
            let wasCancelled = self.cancelled.remove(id) != nil
            let p = ActionProc.parse(o.out)
            var st = ReplyState(phase: .done, sent: shown)
            if wasCancelled { st.phase = .failed; st.error = "已取消" }
            else if o.timedOut { st.phase = .failed; st.error = "超过 15 分钟没回答完，已停止" }
            else if let e = p.error { st.phase = .failed; st.error = "kiro 报错：" + e }
            else if p.text.isEmpty {
                st.phase = .failed
                let e = AI.clean(String(decoding: o.err, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
                st.error = "kiro 没有给出回答" + (o.code != 0 ? "（退出码 \(o.code)" + (e.isEmpty ? "）" : "：" + String(e.suffix(160)) + "）") : "")
            } else { st.answer = p.text }
            st.at = Date()
            self.set(id, st)
            Self.markWho(id, "me")
            if st.phase == .done { ActionStore.shared.notify("💬 " + c.title + " 回答了", String(p.text.prefix(140))) }
        }
    }

    func cancel(_ id: String) {
        guard let p = procs[id] else { return }
        cancelled.insert(id)
        // Kiro Crew 的命令行收到中断会自己停好这一轮；Kiro 直接结束进程
        if case .crew? = info[id]?.route { p.interrupt() }
        else if case .crewFresh? = info[id]?.route { p.interrupt() }
        else { p.terminate() }
    }
    fileprivate func attach(_ id: String, _ p: Process) { procs[id] = p }

    /// 改这条对话登记里的「谁在动」
    static func markWho(_ id: String, _ who: String) {
        Store.shared.mutate { d in
            guard let i = d.conversations.firstIndex(where: { $0.id == id }) else { return }
            d.conversations[i].who = who
            d.conversations[i].updatedAt = nowString()
        }
    }
}

final class ReplyProcBox: @unchecked Sendable {
    let store: ReplyStore, id: String
    init(_ s: ReplyStore, _ i: String) { store = s; id = i }
    var register: @Sendable (Process) -> Void {
        { p in
            let s = self.store, i = self.id
            DispatchQueue.main.async { MainActor.assumeIsolated { s.attach(i, p) } }
        }
    }
}

// MARK: - 界面：回复按钮 + 输入框 + 状态

/// 收起时也能看到的「回复」按钮，和「回到对话」并排。不能回复时是灰的，悬停能看原因
struct ReplyButton: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var c: Conv
    var dark: Bool
    /// 点了以后额外做的事（比如把弹窗里的卡片展开）
    var onOpen: () -> Void = {}
    @ObservedObject private var rs = ReplyStore.shared
    var body: some View {
        let inf = rs.info[c.id]
        let ok = inf?.route.canReply ?? false
        let busy = rs.isBusy(c.id)
        let why: String = {
            guard let inf else { return "正在判断能不能回复…" }
            if case .none(let r) = inf.route { return r }
            return busy ? "正在回复中" : "直接回复这条对话"
        }()
        Group {
            if dark {
                Button { open() } label: {
                    Text("回复").font(.system(size: FS.button)).frame(minWidth: 48).padding(.vertical, 4).padding(.horizontal, 6)  // 弹窗分支（深色），客户端走下面的 else
                        .foregroundStyle(Color(white: 0.75)).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
            } else {
                Button("回复") { open() }
            }
        }
        .disabled(!ok || busy).opacity(ok && !busy ? 1 : 0.4).help(why)
        .task(id: c.id) { await rs.refresh(c, cached: true) }
    }
    func open() { rs.composing.insert(c.id); onOpen() }
}

struct ReplyArea: View {
    /// 客户端（浅色）里尺寸跟着「字体大小」，弹窗（深色）保持原样
    private func zs(_ v: CGFloat) -> CGFloat { dark ? v : cz(v) }
    @ObservedObject private var zoom = ClientZoom.shared
    var c: Conv
    var dark: Bool
    @ObservedObject private var rs = ReplyStore.shared
    @State private var text = ""
    @State private var expanded = false
    @State private var files: [ReplyAttachment] = []

    private var route: ReplyRoute { rs.info[c.id]?.route ?? .none(reason: "") }
    private var running: Bool { rs.info[c.id]?.running ?? false }
    private var isLingee: Bool { if case .lingee = route { return true }; return false }
    private var isCrew: Bool {
        switch route { case .crew, .crewFresh: return true; default: return false }
    }
    private var crewSlot: String {
        if case .crew(let s, _) = route { return s }
        return rs.state(c.id)?.slot ?? ""
    }
    /// 灵基在跑时也能发（会排队）；Kiro / Orca 在跑时不能发
    private var blocked: Bool { running && !isLingee }
    @State private var confirmStop = false
    private var composing: Bool { rs.composing.contains(c.id) }
    private var fs: CGFloat { dark ? FS.small : cz(12) }
    private var body_fs: CGFloat { dark ? FS.body : cz(13) }
    private var sub: Color { dark ? Color(white: 0.55) : .secondary }
    private var fg: Color { dark ? Color(white: 0.8) : .primary }

    var body: some View {
        let st = rs.state(c.id)
        let busy = rs.isBusy(c.id)
        VStack(alignment: .leading, spacing: zs(6)) {
            if isLingee { lingeePanel }
            if let st { stateView(st) }
            if route.canReply {
                if composing && !busy { composer }
                else if !busy, case .kiro = route { Text("Kiro IDE 窗口不会实时刷新这次回复").font(.system(size: fs)).foregroundStyle(sub) }
                else if !busy, case .crewFresh = route, rs.freshSlot(c.id) == nil { Text(crewFreshHint).font(.system(size: fs)).foregroundStyle(sub).fixedSize(horizontal: false, vertical: true) }
            } else if case .none(let why) = route, !why.isEmpty {
                Text(why).font(.system(size: fs)).foregroundStyle(sub)
            } else if rs.info[c.id] == nil {
                Text("正在判断能不能回复…").font(.system(size: fs)).foregroundStyle(sub)
            }
        }
        .task(id: c.id) {
            await rs.refresh(c, cached: true)
            if rs.demoComposing.contains(c.id) { rs.composing.insert(c.id); text = rs.demoText ?? "先按第二种方案做，\n做完告诉我改了哪些文件"; files = rs.demoFiles[c.id] ?? [] }
        }
        .task(id: isLingee) {
            // 灵基对话：卡片显示着就每 4 秒看一次在不在跑、有没有等你允许的命令
            while isLingee && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if isLingee { await rs.refresh(c) }
            }
        }
        .task(id: composing) {
            // 输入框开着时，每 5 秒看一次对话是不是又在跑了
            while composing && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if composing { await rs.refresh(c) }
            }
        }
    }

    var composer: some View {
        VStack(alignment: .leading, spacing: zs(6)) {
            ZStack(alignment: .topLeading) {
                ReplyTextField(text: $text, dark: dark, onSubmit: { submit() }, onAttach: { files.append(contentsOf: $0) })
                    .frame(height: dark ? 76 : cz(76))
                    .background(dark ? Color(white: 0.16) : Color(white: 0.5).opacity(0.08), in: RoundedRectangle(cornerRadius: zs(6)))
                if text.isEmpty {
                    Text("回车发送，Shift+回车换行，可粘贴或拖进图片").font(.system(size: body_fs)).foregroundStyle(sub.opacity(0.7)).padding(.top, zs(6)).padding(.leading, zs(6)).allowsHitTesting(false)
                }
            }
            if !files.isEmpty { attachRow }
            HStack(spacing: zs(8)) {
                btn("发送", prominent: true, disabled: blocked || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty)) { submit() }
                btn("收起") { rs.composing.remove(c.id); clearFiles() }
                if running && isLingee { Text("AI 正在跑，发出去会排队，等这一轮结束后再跑").font(.system(size: fs)).foregroundStyle(dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange) }
                else if blocked { Text("这条对话正在跑，等它停了再回").font(.system(size: fs)).foregroundStyle(dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange) }
                else if case .orca = route { Text("会发到 Orca 里的原聊天").font(.system(size: fs)).foregroundStyle(sub) }
                else if isLingee { Text("会发到灵基里的这个会话").font(.system(size: fs)).foregroundStyle(sub) }
                else if case .kiro = route { Text(rs.allowWrite ? "后台回复：可改文件、跑命令" : "后台回复：只读（读文件、搜索）").font(.system(size: fs)).foregroundStyle(sub) }
                else if case .crew = route { Text("会发到 Kiro Crew 里的这个会话，接着这一轮回答").font(.system(size: fs)).foregroundStyle(sub) }
                else if case .crewFresh = route { Text(rs.freshSlot(c.id) == nil ? "会在 Kiro Crew 新开会话" : "会接着上次新开的 Kiro Crew 会话").font(.system(size: fs)).foregroundStyle(sub) }
            }
            if isCrew { Text("工具审批沿用这个会话自己的设置；遇到要你批准或回答的，这一轮会停下，提示你去 Kiro Crew 处理").font(.system(size: fs)).foregroundStyle(sub).fixedSize(horizontal: false, vertical: true) }
            if case .crewFresh = route, rs.freshSlot(c.id) == nil { Text(crewFreshHint).font(.system(size: fs)).foregroundStyle(sub).fixedSize(horizontal: false, vertical: true) }
            if !files.isEmpty, isLingee { Text("灵基的接口只收文字：图片和文件会存在本机，消息里写上路径，让灵基按路径去读").font(.system(size: fs)).foregroundStyle(sub) }
            if !files.isEmpty, case .orca = route { Text("Orca 的发送命令不能带附件：文件会存在本机，消息里写上路径，让对方按路径去读").font(.system(size: fs)).foregroundStyle(sub) }
            if case .kiro = route { Text("Kiro IDE 窗口不会实时刷新这次回复").font(.system(size: fs)).foregroundStyle(sub) }
        }
    }

    /// 附件缩略图一行，每个带删除
    var attachRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: zs(8)) {
                ForEach(files) { a in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let t = a.thumb { Image(nsImage: t).resizable().scaledToFill() }
                            else { VStack(spacing: zs(2)) { Image(systemName: "doc").font(.system(size: zs(18))); Text(a.name).font(.system(size: zs(10))).lineLimit(1) }.foregroundStyle(sub).padding(zs(4)) }
                        }
                        .frame(width: zs(56), height: zs(56)).clipShape(RoundedRectangle(cornerRadius: zs(6)))
                        .background(dark ? Color(white: 0.2) : Color(white: 0.5).opacity(0.12), in: RoundedRectangle(cornerRadius: zs(6)))
                        Button { ReplyFiles.remove(a); files.removeAll { $0.id == a.id } } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: zs(15))).foregroundStyle(.white, Color.black.opacity(0.6))
                        }.buttonStyle(.plain).offset(x: zs(5), y: zs(-5)).help("去掉这个文件")
                    }.help(a.url.path)
                }
            }.padding(.top, zs(5)).padding(.trailing, zs(6))
        }
    }

    var crewFreshHint: String { "这条对话在 Kiro Crew 里对不上原会话（可能是 Kiro Crew 派出的子会话），没法直接接着说：发出去会在同一目录新开一个会话，带上这条对话的标题和下一步当前情" }

    func clearFiles() { files.forEach { ReplyFiles.remove($0) }; files = [] }

    func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !files.isEmpty, !blocked else { return }
        rs.send(c, route: route, text: t, files: files.map { $0.url })
        text = ""; files = []; rs.composing.remove(c.id)
    }

    @ViewBuilder func stateView(_ st: ReplyState) -> some View {
        switch st.phase {
        case .sendingOrca:
            Text("正在发到 Orca…").font(.system(size: fs)).foregroundStyle(sub)
        case .sentOrca:
            VStack(alignment: .leading, spacing: zs(2)) {
                HStack(spacing: zs(6)) {
                    Badge(text: "已发到 Orca", fg: dark ? Color(red: 0.5, green: 0.85, blue: 0.65) : Pal.green, bg: (dark ? Color.green : Pal.green).opacity(0.15), fs: fs)
                    Text("回答在 Orca 里看").font(.system(size: fs)).foregroundStyle(sub)
                    Spacer()
                    btn("知道了") { rs.dismiss(c.id) }
                }
                Text("你说：" + st.sent).font(.system(size: fs)).foregroundStyle(sub).lineLimit(2)
            }
        case .sentLingee:
            VStack(alignment: .leading, spacing: zs(2)) {
                HStack(spacing: zs(6)) {
                    Badge(text: "已发送，AI 接着跑", fg: dark ? Color(red: 0.5, green: 0.85, blue: 0.65) : Pal.green, bg: (dark ? Color.green : Pal.green).opacity(0.15), fs: fs)
                    Spacer()
                    btn("知道了") { rs.dismiss(c.id) }
                }
                if !st.answer.isEmpty { Text(st.answer).font(.system(size: fs)).foregroundStyle(dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange) }
                Text("你说：" + st.sent).font(.system(size: fs)).foregroundStyle(sub).lineLimit(2)
                Text("回答在灵基里看").font(.system(size: fs)).foregroundStyle(sub)
            }
        case .running:
            VStack(alignment: .leading, spacing: zs(2)) {
                HStack(spacing: zs(6)) {
                    ProgressView().controlSize(dark ? .small : UI.smallControl)
                    Badge(text: isCrew ? "Kiro Crew 在跑" : "AI 在跑", fg: dark ? Color(red: 0.56, green: 0.69, blue: 1) : Pal.blue, bg: (dark ? Color(red: 0.11, green: 0.17, blue: 0.29) : Pal.blue.opacity(0.12)), fs: fs)
                    Spacer()
                    if isCrew, !crewSlot.isEmpty { btn("在 Kiro Crew 打开") { CrewCLI.open(crewSlot) } }
                    btn("取消") { rs.cancel(c.id) }
                }
                Text("你说：" + st.sent).font(.system(size: fs)).foregroundStyle(sub).lineLimit(2)
                if let p = st.progress, !p.isEmpty { Text(p).font(.system(size: fs)).foregroundStyle(sub).lineLimit(1) }
                if let n = st.note, !n.isEmpty { Text(n).font(.system(size: fs)).foregroundStyle(dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange).fixedSize(horizontal: false, vertical: true) }
            }
        case .asked:
            VStack(alignment: .leading, spacing: zs(3)) {
                HStack(spacing: zs(6)) {
                    Badge(text: "要你处理", fg: dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange, bg: Color.orange.opacity(0.16), fs: fs)
                    Spacer()
                    btn("去 Kiro Crew 处理", prominent: true) { CrewCLI.open(st.slot ?? crewSlot) }.fixedSize()
                    btn("知道了") { rs.dismiss(c.id) }.fixedSize()
                }
                Text("你说：" + st.sent).font(.system(size: fs)).foregroundStyle(sub).lineLimit(2)
                ForEach(st.asks ?? [], id: \.self) { a in Text(a).font(.system(size: fs)).foregroundStyle(fg).lineLimit(3) }
                if !st.answer.isEmpty { Text(st.answer).font(.system(size: fs)).foregroundStyle(sub).lineLimit(4).textSelection(.enabled) }
                Text("这一轮已停下：在 Kiro Crew 里批准或回答后，让它接着做").font(.system(size: fs)).foregroundStyle(sub)
            }
            .padding(zs(8)).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(dark ? 0.10 : 0.08), in: RoundedRectangle(cornerRadius: zs(6)))
        case .done:
            VStack(alignment: .leading, spacing: zs(4)) {
                HStack(spacing: zs(6)) {
                    Badge(text: "AI 回答", fg: dark ? Color(red: 0.5, green: 0.85, blue: 0.65) : Pal.green, bg: (dark ? Color.green : Pal.green).opacity(0.15), fs: fs)
                    Text("你说：" + st.sent).font(.system(size: fs)).foregroundStyle(sub).lineLimit(1)
                    Spacer()
                    if isCrew, let sl = st.slot ?? (crewSlot.isEmpty ? nil : crewSlot), !sl.isEmpty { btn("在 Kiro Crew 打开") { CrewCLI.open(sl) } }
                    btn("收起回答") { rs.dismiss(c.id) }
                }
                let (pv, long) = MD.preview(st.answer, lines: 6, chars: 260)
                MarkdownView(text: long && !expanded ? pv : st.answer, size: body_fs, color: fg, dark: dark)
                if long { btn(expanded ? "折叠" : "展开全部") { withAnimation(.easeOut(duration: 0.12)) { expanded.toggle() } } }
            }
            .padding(zs(8)).frame(maxWidth: .infinity, alignment: .leading)
            .background(dark ? Color(white: 0.14) : Color(white: 0.5).opacity(0.08), in: RoundedRectangle(cornerRadius: zs(6)))
        case .failed:
            HStack(alignment: .top, spacing: zs(6)) {
                Text(st.error).font(.system(size: fs)).foregroundStyle(dark ? Color(red: 1, green: 0.6, blue: 0.6) : Pal.red).fixedSize(horizontal: false, vertical: true)
                Spacer()
                btn("知道了") { rs.dismiss(c.id) }
            }
        }
    }

    /// 灵基会话：等你允许的命令（只给「允许这一次」「拒绝」）+ 正在跑时的「停止」（二次确认）
    @ViewBuilder var lingeePanel: some View {
        let perms = rs.info[c.id]?.perms ?? []
        VStack(alignment: .leading, spacing: zs(6)) {
            ForEach(perms) { p in
                VStack(alignment: .leading, spacing: zs(5)) {
                    HStack(spacing: zs(6)) {
                        Badge(text: "等你允许执行", fg: dark ? Color(red: 1, green: 0.75, blue: 0.4) : Pal.orange, bg: Color.orange.opacity(0.16), fs: fs)
                        if !p.reason.isEmpty { Text(p.reason).font(.system(size: fs)).foregroundStyle(sub) }
                    }
                    Text(p.command).font(.system(size: fs, design: .monospaced)).foregroundStyle(fg).lineLimit(6).textSelection(.enabled)
                        .padding(zs(6)).frame(maxWidth: .infinity, alignment: .leading)
                        .background(dark ? Color(white: 0.09) : Color(white: 0.5).opacity(0.1), in: RoundedRectangle(cornerRadius: zs(5)))
                    HStack(spacing: zs(8)) {
                        btn("允许这一次", prominent: true) { rs.lingeeAnswer(c, p, .once) }
                        btn("拒绝") { rs.lingeeAnswer(c, p, .reject) }
                    }
                }
                .padding(zs(8)).background(Color.orange.opacity(dark ? 0.10 : 0.08), in: RoundedRectangle(cornerRadius: zs(6)))
            }
            if running {
                HStack(spacing: zs(8)) {
                    ProgressView().controlSize(dark ? .small : UI.smallControl)
                    Text("灵基里 AI 正在跑").font(.system(size: fs)).foregroundStyle(sub)
                    Spacer()
                    if confirmStop {
                        Text("确定停止？").font(.system(size: fs)).foregroundStyle(sub)
                        btn("确定停止", prominent: true) { confirmStop = false; rs.lingeeStop(c) }
                        btn("不停") { confirmStop = false }
                    } else { btn("停止") { confirmStop = true } }
                }
            }
        }
    }

    func btn(_ t: String, prominent: Bool = false, disabled: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: dark ? FS.button : 12)).padding(.vertical, zs(3)).padding(.horizontal, zs(8))
                .foregroundStyle(prominent ? Color.white : (dark ? Color(white: 0.8) : Color.primary))
                .background(prominent ? Pal.blue : (dark ? Color(white: 0.15) : Color(white: 0.5).opacity(0.14)), in: RoundedRectangle(cornerRadius: zs(6)))
                .opacity(disabled ? 0.4 : 1)
        }.buttonStyle(.plain).disabled(disabled)
    }
}
