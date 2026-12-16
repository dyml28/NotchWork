import Foundation

// MARK: - 云之家「自己发给自己」：总管的一个入口
// 主人在云之家（手机）里给自己发文字消息 → 桌宠每 5 秒查一次这一个对话 → 新的文字消息交给「助手」页签的总管，
// 和主人在助手页签里直接说话一样（总管照常分派给别的 bot）→ 做完把结果发回这个对话。
// - 要不要先回一句「收到，处理中」由总管判断：打招呼、一句话能答的、查一下马上有结果的，只发一条结果；
//   要转交 bot 做多步、耗时的事（总管分派时没标 quick），先回「收到，处理中」（不贴原话），做完再发结果。
//   总管 60 秒还没做完（判断成简单的却慢了，或迟迟没给出判断），也补发一句「收到，处理中」兜底。
// - 只盯这一个对话：从最近会话里认出「两段一样的私聊」（groupId 形如 X-X），认出来后记下，不再每次刷新会话列表。
// - 平时每次只发一个轻量请求：拿上次读到的最后一条往后读（--type new）；两次检查之间发了不止一页（10 条）就一直往后翻到没有更多。第一次打开时以当时的最后一条为起点，不处理历史消息。
// - 读到的消息先排队，同一时间只交给总管一条，按顺序做。处理完（或跳过）才推进记下的游标，桌宠重启后从游标接着读，
//   重启期间发的、上次没做完的都会再做；已经做完的记在 done 里，不会做第二遍。
// - 防死循环：桌宠自己发出去的每条消息记下 msgId（和发送放在同一把锁里，读不到「刚发出、还没记上」的那条），读到就跳过；
//   另外最近发过的原文也记着，作为后备（发出去了但没拿到编号时靠它认）。发出去的消息不加任何固定开头；
//   以前版本发的带「【桌宠】」开头的旧消息照样跳过，不当成新指令。
// - 只收文字（text / md）；文件、图片、系统提示跳过。
// - 多轮对话按引用回复分：主人引用回复某条（自己以前的指令，或桌宠发回的「收到」、结果），就接着那条所属的总管对话聊；
//   不是引用回复的一律开新对话。引用的是桌宠没处理过的旧消息，也开新对话，把被引用内容的摘要带上作背景。
//   每条消息属于哪个对话记在 threads 里（按 replyMsgId 找，找不到再按 replyRootMsgId 找）；桌宠发回的都引用主人那条指令。
// - 限流（10000429 / rate_limit / 请求过于频繁）：先等 15 秒，再限流等 30 秒，再往后每次 60 秒；一成功就恢复每 5 秒。
//   同一个云之家账号 FRIDAY 也在用，它一阵阵地发很多请求，限流多半是它那阵引起的，所以第一次只短等一下。读失败不推进游标，不漏消息。
// - 读请求最多等 10 秒（平时 0.3 秒就回），没回就算这次没查到，下一轮照常 5 秒后再试，不额外等。
// - 登录过期、本机没有 yzj-cli：停下不再每 5 秒试，设置里那一项上显示一句原因；之后每 5 分钟悄悄再试一次，或主人重开开关时马上试。
// - 日志 yzj-self.log：每次调 yzj-cli 的用时和结果、读到新消息比发送时晚了多少秒、每次等待的原因和时长。不记消息内容和凭证；
//   超过 1 MB 换成 yzj-self.log.1（只留这一份旧的），合起来大约最近三四天。

enum YzjFail: Error, Equatable {
    case auth, rateLimit, missing, timeout, other(String)
}

/// 云之家自聊的轻量日志：一行一件事，不记消息内容和凭证
enum YzjLog {
    static var file: String { (Paths.home as NSString).appendingPathComponent("yzj-self.log") }
    static var maxBytes = 1_000_000
    /// 测试用：不写文件，记在这里
    nonisolated(unsafe) static var memory: [String]? = nil
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()
    static func time(_ d: Date) -> String { fmt.string(from: d) }
    /// 云之家的发送时间（2026-12-16 13:57:12.072，本地时间）
    static func parse(_ s: String) -> Date? {
        if let d = fmt.date(from: s) { return d }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }
    static func write(_ s: String) {
        let line = time(Date()) + " " + s + "\n"
        if memory != nil { memory?.append(line); return }
        let fm = FileManager.default
        if let a = try? fm.attributesOfItem(atPath: file), ((a[.size] as? NSNumber)?.intValue ?? 0) > maxBytes {
            let old = file + ".1"
            try? fm.removeItem(atPath: old)
            try? fm.moveItem(atPath: file, toPath: old)
        }
        if !fm.fileExists(atPath: file) { fm.createFile(atPath: file, contents: nil) }
        guard let h = FileHandle(forWritingAtPath: file) else { return }
        h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    }
}

@MainActor
final class YzjSelfChat: ObservableObject {
    static let shared = YzjSelfChat()
    static let enabledKey = "yzjSelfChat"
    /// 以前版本发回的消息带这个开头；现在不再加，只用来认出旧消息、跳过它们
    static let legacyMark = "【桌宠】"
    /// 结果最多发多少字，再长就截断、提示去桌宠里看全文
    static let maxLen = 1500
    static let interval: TimeInterval = 5
    /// 限流后一次次拉长的等待：15、30，之后每次 60 秒；一成功就从头来
    static let rateDelays: [TimeInterval] = [15, 30, 60]
    static let rateDelay: TimeInterval = 60
    static let pauseDelay: TimeInterval = 300
    /// 读最多等多久、发最多等多久
    static let readTimeout: TimeInterval = 10
    static let sendTimeout: TimeInterval = 20
    /// 先回的那句确认
    static let ackText = "收到，处理中"
    /// 一次检查最多往后翻几页（每页 10 条）
    static let maxPages = 30

    /// 测试用：不读写本机设置
    static var memoryEnabled: Bool? = nil
    /// 总管多久还没做完就补发「收到，处理中」（测试时调短）
    var ackDelay: TimeInterval = 60

    struct State: Codable, Equatable {
        var groupId: String?
        /// 处理完（或跳过）的最后一条
        var cursor: String?
        /// 桌宠自己发出去的消息编号（最近 300 条）
        var sent: [String] = []
        /// 桌宠最近发出去的原文（后备判断）
        var sentText: [String] = []
        /// 游标后面已经做完的（前面还有没做完的时，游标推不过去）
        var done: [String] = []
        /// 每条消息属于哪个对话（主人的指令、桌宠发回的「收到」和结果都记），值是这个对话第一条指令的编号
        var threads: [String: String]? = nil
        /// 记的先后（太多时先丢旧的）
        var threadKeys: [String]? = nil
    }

    struct Entry: Equatable {
        var id: String; var text: String?; var finished: Bool
        /// 引用回复：直接回复的那条、这串回复最开始的那条、被引用内容的摘要
        var replyTo: String? = nil
        var replyRoot: String? = nil
        var summary: String? = nil
    }

    /// 设置里那一项上显示的一句话；problem 为真时显示成提醒色
    @Published private(set) var status = ""
    @Published private(set) var problem = false
    @Published private(set) var working = false
    @Published private(set) var queued = 0
    /// 上次成功查到云之家的时间（设置里显示「上次查询：x 秒前」）
    @Published private(set) var lastOK: Date?
    /// 在等限流时，等到什么时候
    @Published private(set) var rateUntil: Date?

    private(set) var state = State()
    private var pending: [Entry] = []
    /// 这次运行里已经读到哪一条（只在内存里，读失败不推进）
    private var fetchCursor: String?
    private var loop: Task<Void, Never>?
    private(set) var notBefore = Date.distantPast
    private var gateBusy = false
    /// 连着限流了几次（一成功就清零）
    private(set) var rateStep = 0
    private var lastTick: Date?

    /// 跑 yzj-cli（测试时换成假的）：返回 nil 表示本机没有 yzj-cli
    var exec: (_ args: [String], _ timeout: TimeInterval) async -> ActionProc.Out? = { args, timeout in
        guard let exe = ToolFinder.find("yzj-cli") else { return nil }
        return await ActionProc.run(exe, args, cwd: NSHomeDirectory(), env: ActionProc.env(forExe: exe), timeout: timeout)
    }
    /// 交给总管（测试时换成假的）：返回做没做成和要发回去的话
    /// thread：这句属于哪个对话；background：引用了桌宠没处理过的旧消息时，被引用的摘要；
    /// long：总管判断要转交、得等一会儿时叫一下（桌宠先回「收到，处理中」）
    var handler: (_ text: String, _ thread: String, _ background: String?, _ long: @escaping @MainActor () -> Void) async -> (ok: Bool, text: String) = { text, thread, bg, long in
        await AssistantStore.shared.runExternal(text, source: "yzj", thread: thread, background: bg, onLong: long)
    }

    static var file: String { (Paths.home as NSString).appendingPathComponent("yzj-self.json") }

    init() { load() }

    // MARK: 开关

    /// 主人的开关（默认关）
    var switchOn: Bool {
        get { Self.memoryEnabled ?? UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            if Self.memoryEnabled != nil { Self.memoryEnabled = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
            objectWillChange.send()
            refresh()
        }
    }
    /// 真正开着：开关开、yzj-cli 这个外部工具也开着
    var active: Bool { switchOn && ToolSwitch.isOn("yzj-cli") }

    /// 开关或外部工具变了：马上开始或停下
    func refresh() {
        if active {
            if loop == nil {
                notBefore = .distantPast
                problem = false; status = "开着：正在连云之家…"
                YzjLog.write("开始：每 \(Int(Self.interval)) 秒查一次")
                loop = Task { [weak self] in
                    while !Task.isCancelled {
                        await self?.tick()
                        // 下一次：5 秒后；在等限流、登录的，等到那个时候（不再按 5 秒取整，等 15 秒就是 15 秒）
                        guard let nb = self?.notBefore else { return }
                        let next = max(Date().addingTimeInterval(Self.interval), nb)
                        while !Task.isCancelled, Date() < next {
                            try? await Task.sleep(nanoseconds: UInt64(min(1, max(0.05, next.timeIntervalSinceNow)) * 1_000_000_000))
                        }
                    }
                }
            }
        } else {
            if loop != nil { YzjLog.write("停下：开关关了") }
            loop?.cancel(); loop = nil
            problem = false
            status = switchOn ? "yzj-cli 在上面关掉了，打开它才能用" : ""
        }
    }

    func start() { refresh() }

    // MARK: 存取
    private func load() {
        guard let d = FileManager.default.contents(atPath: Self.file), let s = try? JSONDecoder().decode(State.self, from: d) else { return }
        state = s
    }
    private func save() {
        guard !halted else { return }
        state.sent = Array(state.sent.suffix(300))
        state.sentText = Array(state.sentText.suffix(30))
        state.done = Array(state.done.suffix(300))
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        if let b = try? enc.encode(state) { try? b.write(to: URL(fileURLWithPath: Self.file), options: .atomic) }
    }
    /// 测试用：不等限流、登录过期的延后
    func clearWait() { notBefore = .distantPast; rateUntil = nil }
    /// 测试用：当作桌宠退出了，这个实例之后什么都不做、不写文件
    private var halted = false
    func resetMemoryOnly() { halted = true; loop?.cancel(); loop = nil }

    // MARK: 调 yzj-cli

    /// 解析 yzj-cli 的输出：登录过期、限流、成功、别的失败
    static func classify(code: Int32, out: Data, err: Data, timedOut: Bool = false) -> Result<[String: Any], YzjFail> {
        if timedOut { return .failure(.timeout) }
        let outJ = try? JSONSerialization.jsonObject(with: out) as? [String: Any]
        let errJ = try? JSONSerialization.jsonObject(with: err) as? [String: Any]
        let e = (errJ?["error"] ?? outJ?["error"]) as? [String: Any]
        let type = e?["type"] as? String, sub = e?["subtype"] as? String
        let ecode = (e?["code"] as? NSNumber)?.intValue ?? Int((e?["code"] as? String) ?? "") ?? 0
        let raw = String(decoding: out, as: UTF8.self) + String(decoding: err, as: UTF8.self)
        if sub == "rate_limit" || ecode == 10000429 || raw.contains("请求过于频繁") || raw.contains("10000429") { return .failure(.rateLimit) }
        if code == 3 || type == "authentication" || ecode == 10000400 || ecode == 93001 { return .failure(.auth) }
        if code == 0, let j = outJ, (j["success"] as? Bool) != false { return .success(j) }
        let msg = (e?["message"] as? String) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failure(.other(msg.isEmpty ? "退出码 \(code)" : String(msg.prefix(80))))
    }

    /// 读和发共用一把锁：发出去的消息编号记上之前，不会被读到
    private func gated<T>(_ f: () async -> T) async -> T {
        while gateBusy { try? await Task.sleep(nanoseconds: 100_000_000) }
        gateBusy = true
        defer { gateBusy = false }
        return await f()
    }

    private func call(_ args: [String]) async -> Result<[String: Any], YzjFail> {
        let send = args.starts(with: ["im", "message", "send"])
        let what = send ? "发" : args.starts(with: ["im", "message", "list"]) ? "读" : "找对话"
        let t0 = Date()
        let o = await exec(args, send ? Self.sendTimeout : Self.readTimeout)
        let r: Result<[String: Any], YzjFail> = o.map { Self.classify(code: $0.code, out: $0.out, err: $0.err, timedOut: $0.timedOut) } ?? .failure(.missing)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let res: String
        switch r {
        case .success: res = "成功"
        case .failure(.rateLimit): res = "限流"
        case .failure(.timeout): res = "超时"
        case .failure(.auth): res = "登录过期"
        case .failure(.missing): res = "没有 yzj-cli"
        case .failure(.other(let m)): res = "其他失败：" + m.replacingOccurrences(of: "\n", with: " ")
        }
        YzjLog.write("调用 \(what) \(ms)ms \(res)")
        switch r {
        case .success:
            rateStep = 0; rateUntil = nil
            if !send { lastOK = Date() }
        case .failure(.rateLimit):
            let d = Self.rateDelays[min(rateStep, Self.rateDelays.count - 1)]
            rateStep += 1
            notBefore = Date().addingTimeInterval(d); rateUntil = notBefore
            YzjLog.write("等待 \(Int(d))s 原因=限流（连续第 \(rateStep) 次）")
        default: break
        }
        return r
    }

    // MARK: 读

    /// 「自己发给自己」的对话：私聊，groupId 两段一样
    static func isSelfChat(_ g: [String: Any]) -> Bool {
        guard (g["groupType"] as? NSNumber)?.intValue == 1, let id = g["groupId"] as? String else { return false }
        let p = id.split(separator: "-", omittingEmptySubsequences: false)
        return p.count == 2 && !p[0].isEmpty && p[0] == p[1]
    }

    static func list(_ j: [String: Any]) -> [[String: Any]] { ((j["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? [] }

    /// 按发送时间排（时间文字是 2026-12-16 13:57:12.072 这种，按字面排就是先后）
    static func sorted(_ l: [[String: Any]]) -> [[String: Any]] {
        l.enumerated().sorted { a, b in
            let ta = (a.element["sendTime"] as? String) ?? "", tb = (b.element["sendTime"] as? String) ?? ""
            return ta != tb ? ta < tb : a.offset < b.offset
        }.map(\.element)
    }

    static func isText(_ m: [String: Any]) -> Bool {
        ["text", "md", "markdown"].contains(((m["msgType"] as? String) ?? "").lowercased())
    }

    /// 一次查询。外面每 5 秒调一次
    func tick() async {
        guard active, !halted, Date() >= notBefore else { return }
        // 两次检查隔得太久（又不是在等），记一笔：能看出检查循环有没有被耽误
        let now = Date()
        if let l = lastTick, now.timeIntervalSince(l) > Self.interval * 2.5 { YzjLog.write("检查间隔偏长：距上次 \(Int(now.timeIntervalSince(l)))s") }
        lastTick = now
        // 发消息正在用锁时等它发完（最多几秒），不跳过这一轮
        await gated { await poll() }
    }

    private func fail(_ f: YzjFail) {
        switch f {
        case .rateLimit:
            problem = false
            status = "云之家说请求太频繁，先等一会儿再查"
        case .timeout:
            problem = false
            status = "云之家这次 \(Int(Self.readTimeout)) 秒没响应，下一轮接着查"
            YzjLog.write("等待 \(Int(Self.interval))s 原因=超时，下一轮照常")
        case .auth:
            problem = true
            status = "云之家登录已过期，请在终端运行 yzj-cli auth login，登录好后会自动接着查"
            notBefore = Date().addingTimeInterval(Self.pauseDelay)
            YzjLog.write("等待 \(Int(Self.pauseDelay))s 原因=登录过期")
        case .missing:
            problem = true
            status = "本机没找到 yzj-cli：先在上面装好它"
            notBefore = Date().addingTimeInterval(Self.pauseDelay)
            YzjLog.write("等待 \(Int(Self.pauseDelay))s 原因=没有 yzj-cli")
        case .other(let m):
            problem = true
            status = "这次没查到云之家：\(m)，稍后再试"
            notBefore = Date().addingTimeInterval(30)
            YzjLog.write("等待 30s 原因=其他失败")
        }
    }

    /// 设置里那一项上的一句状态：上次查询是多久以前，在等限流时还要等多久
    func pulse(_ now: Date = Date()) -> String {
        var parts: [String] = []
        if let t = lastOK {
            let s = max(0, Int(now.timeIntervalSince(t)))
            parts.append("上次查询：" + (s < 60 ? "\(s) 秒前" : s < 3600 ? "\(s / 60) 分钟前" : "\(s / 3600) 小时前"))
        }
        if let r = rateUntil, r > now { parts.append("云之家限流，\(Int(r.timeIntervalSince(now).rounded(.up))) 秒后再查") }
        return parts.joined(separator: " · ")
    }

    private func listening() {
        status = working ? "在处理你发来的一条" + (queued > 0 ? "，后面还有 \(queued) 条排队" : "") : "开着：每 \(Int(Self.interval)) 秒看一次你在云之家发给自己的消息"
    }

    private func poll() async {
        // 1. 找到「自己发给自己」的对话（只在还不知道时找，最多翻 3 页最近会话）
        if state.groupId == nil {
            var found: String?
            pages: for page in 1...3 {
                switch await call(["im", "group", "recent", "--limit", "20", "--page", "\(page)"]) {
                case .failure(let f): fail(f); return
                case .success(let j):
                    if let g = Self.list(j).first(where: Self.isSelfChat) { found = g["groupId"] as? String }
                    let more = ((j["data"] as? [String: Any])?["more"] as? Bool) == true
                    if found != nil || !more { break pages }
                }
            }
            guard let gid = found else {
                problem = true
                status = "云之家最近的会话里没找到你和自己的对话：先在手机上给自己发一条消息"
                notBefore = Date().addingTimeInterval(Self.rateDelay)
                YzjLog.write("等待 \(Int(Self.rateDelay))s 原因=没找到自聊对话")
                return
            }
            state.groupId = gid; save()
        }
        guard let gid = state.groupId else { return }
        // 2. 第一次：以当前最后一条为起点，不处理以前的
        if state.cursor == nil {
            switch await call(["im", "message", "list", "--group-id", gid, "--type", "newest", "--limit", "10"]) {
            case .failure(let f): fail(f); return
            case .success(let j):
                guard let last = Self.sorted(Self.list(j)).last?["msgId"] as? String else { problem = false; listening(); return }
                state.cursor = last; save()
                fetchCursor = last
                problem = false
                listening()
                return
            }
        }
        // 3. 从上次读到的往后读：一页 10 条，两次检查之间发了不止一页就一直往后翻，直到没有更多
        var failed: YzjFail?
        pages: for _ in 0..<Self.maxPages {
            let from = fetchCursor ?? state.cursor!
            switch await call(["im", "message", "list", "--group-id", gid, "--type", "new", "--msg-id", from, "--limit", "10"]) {
            case .failure(let f): failed = f; break pages
            case .success(let j):
                var moved = false
                for m in Self.sorted(Self.list(j)) {
                    guard let id = m["msgId"] as? String, !id.isEmpty, id != from else { continue }
                    fetchCursor = id; moved = true
                    if pending.contains(where: { $0.id == id }) { continue }
                    if state.done.contains(id) { pending.append(Entry(id: id, text: nil, finished: true)); continue }
                    let t = pick(m)
                    let r = Self.reply(m)
                    pending.append(Entry(id: id, text: t, finished: t == nil, replyTo: r.to, replyRoot: r.root, summary: r.summary))
                    let st = (m["sendTime"] as? String) ?? ""
                    let lag = YzjLog.parse(st).map { "，晚了 \(Int(Date().timeIntervalSince($0).rounded()))s" } ?? ""
                    YzjLog.write("新消息 \(id) 发送于 \(st)\(lag) \(t == nil ? "跳过" : "交给总管")")
                }
                let more = ((j["data"] as? [String: Any])?["more"] as? Bool) == true
                if !more || !moved { break pages }
            }
        }
        // 翻到一半失败的：已经读到的照常排队，没读到的下次从这里接着读
        advance()
        if let f = failed { fail(f) } else { problem = false; listening() }
        drain()
    }

    /// 引用回复的信息（在 param 里；普通消息没有）。param 可能是对象，也可能是一段 JSON 文字
    static func reply(_ m: [String: Any]) -> (to: String?, root: String?, summary: String?) {
        var p = m["param"] as? [String: Any]
        if p == nil, let s = m["param"] as? String { p = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }
        func str(_ k: String) -> String? { (p?[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return (str("replyMsgId"), str("replyRootMsgId"), str("replySummary"))
    }

    /// 某条消息属于哪个对话
    func thread(of id: String) -> String? { state.threads?[id] }
    private func link(_ id: String, _ th: String) {
        if state.threads == nil { state.threads = [:]; state.threadKeys = [] }
        if state.threads?[id] == nil { state.threadKeys?.append(id) }
        state.threads?[id] = th
        while (state.threadKeys?.count ?? 0) > 1000, let o = state.threadKeys?.removeFirst() { state.threads?[o] = nil }
    }
    /// 这条指令归哪个对话：引用了记得的消息就接着那个对话；否则开新对话（编号就是这条）
    func resolve(_ e: Entry) -> (thread: String, background: String?) {
        if let t = e.replyTo.flatMap(thread(of:)) ?? e.replyRoot.flatMap(thread(of:)) { return (t, nil) }
        return (e.id, e.replyTo != nil || e.replyRoot != nil ? e.summary : nil)
    }

    /// 这条要不要交给总管：要就返回文字，跳过返回 nil
    func pick(_ m: [String: Any]) -> String? {
        let id = (m["msgId"] as? String) ?? ""
        if state.sent.contains(id) { return nil }
        guard Self.isText(m) else { return nil }
        let t = ((m["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix(Self.legacyMark) || state.sentText.contains(t) { return nil }
        return t
    }

    /// 把排在最前面、已经做完的推出去，游标跟着往前
    private func advance() {
        var moved = false
        while let f = pending.first, f.finished {
            pending.removeFirst()
            state.cursor = f.id
            state.done.removeAll { $0 == f.id }
            moved = true
        }
        for e in pending where e.finished && !state.done.contains(e.id) { state.done.append(e.id); moved = true }
        queued = pending.filter { !$0.finished }.count - (working ? 1 : 0)
        if queued < 0 { queued = 0 }
        if moved { save() }
    }

    // MARK: 交给总管、发回去

    private func drain() {
        guard !working, let e = pending.first(where: { !$0.finished }), let text = e.text else { return }
        working = true
        advance()
        // 刚遇到限流、登录过期的，那句提示留着，不盖掉
        if !problem && Date() >= notBefore { listening() }
        let (th, bg) = resolve(e)
        link(e.id, th); save()
        Task {
            // 「收到，处理中」最多发一次：总管判断要转交耗时的，或兜底时间到了还没做完
            let ack = AckOnce()
            let fire: @MainActor (String) -> Void = { why in
                guard !ack.fired, !self.halted else { return }
                ack.fired = true
                YzjLog.write("先回处理中 原因=\(why)")
                ack.task = Task { _ = await self.send(Self.ackText, replyTo: e.id, thread: th) }
            }
            let delay = self.ackDelay
            let timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if !Task.isCancelled { fire("超过\(Int(delay))秒") }
            }
            let r = await self.handler(text, th, bg) { fire("总管判断要转交") }
            timer.cancel()
            await ack.task?.value
            if self.halted { return }
            let body = r.ok ? r.text : "没做成：" + r.text
            _ = await self.send(Self.fit(body), md: Self.looksMarkdown(body), replyTo: e.id, thread: th)
            if let i = self.pending.firstIndex(where: { $0.id == e.id }) { self.pending[i].finished = true }
            self.working = false
            self.advance()
            if self.active && !self.problem && Date() >= self.notBefore { self.listening() }
            self.drain()
        }
    }

    @MainActor final class AckOnce { var fired = false; var task: Task<Void, Never>? = nil }

    /// 太长就截断，提示去桌宠里看全文
    static func fit(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > maxLen else { return t.isEmpty ? "（\(bossName)没有回答）" : t }
        return String(t.prefix(maxLen)) + "\n\n……（太长了，后面的到\(appName)「助手」页签里看全文）"
    }

    /// 带换行、列表、加粗、标题这类格式的，用 Markdown 发
    static func looksMarkdown(_ s: String) -> Bool {
        s.contains("\n") || s.contains("**") || s.contains("`") || s.contains("# ") || s.contains("](")
    }

    /// 发一条到自聊对话，记下编号。限流时按 15、30、60 秒拉长等待后重试，最多 4 次
    @discardableResult
    /// replyTo：引用回复主人的哪条指令；thread：发出去的这条记到哪个对话
    func send(_ text: String, md: Bool = false, replyTo: String? = nil, thread: String? = nil) async -> Bool {
        guard let gid = state.groupId else { return false }
        for _ in 0..<4 {
            // 在锁外面等限流：等的时候不占锁
            let wait = notBefore.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            let r: Result<[String: Any], YzjFail> = await gated {
                var args = ["im", "message", "send", "--group-id", gid, "--msg-type", md ? "md" : "text", "--content", text]
                if let rt = replyTo { args += ["--reply-msg-id", rt] }
                let r = await call(args)
                state.sentText.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                if case .success(let j) = r, let id = Self.findMsgId(j) {
                    state.sent.append(id)
                    if let th = thread { link(id, th) }
                }
                save()
                return r
            }
            switch r {
            case .success: return true
            case .failure(.rateLimit): continue
            case .failure(let f): fail(f); return false
            }
        }
        return false
    }

    static func findMsgId(_ any: Any) -> String? {
        if let d = any as? [String: Any] {
            if let s = d["msgId"] as? String, !s.isEmpty { return s }
            for v in d.values { if let s = findMsgId(v) { return s } }
        } else if let a = any as? [Any] {
            for v in a { if let s = findMsgId(v) { return s } }
        }
        return nil
    }
}
