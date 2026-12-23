import Foundation
import AppKit
import PDFKit

// MARK: - 云之家「自己发给自己」：总管的一个入口
// 主人在云之家（手机）里给自己发文字消息 → 桌宠每 5 秒查一次这一个对话 → 新的文字消息交给「助手」页签的总管，
// 和主人在助手页签里直接说话一样（总管照常分派给别的 bot）→ 做完把结果发回这个对话。
// - 要不要先回一句「收到，处理中」由总管判断：打招呼、一句话能答的、查一下马上有结果的，只发一条结果；
//   要转交 bot 做多步、耗时的事（总管分派时没标 quick），先回「收到，处理中」（不贴原话），做完再发结果。
//   总管 60 秒还没做完（判断成简单的却慢了，或迟迟没给出判断），也补发一句「收到，处理中」兜底。
// - 只盯这一个对话：从最近会话里认出「两段一样的私聊」（groupId 形如 X-X），认出来后记下，不再每次刷新会话列表。
// - 优先看小灵同步的自聊消息编号，变化或小灵不可用时才用 CLI 增量查：拿上次读到的最后一条往后读（--type new）；两次检查之间发了不止一页（10 条）就一直往后翻到没有更多。第一次打开时以当时的最后一条为起点，不处理历史消息。
// - 读到的消息先排队，同一时间只交给总管一条，按顺序做。处理完（或跳过）才推进记下的游标，桌宠重启后从游标接着读，
//   重启期间发的、上次没做完的都会再做；已经做完的记在 done 里，不会做第二遍。
// - 防死循环：桌宠自己发出去的每条消息记下 msgId（和发送放在同一把锁里，读不到「刚发出、还没记上」的那条），读到就跳过；
//   另外最近发过的原文也记着，作为后备（发出去了但没拿到编号时靠它认）。发出去的消息不加任何固定开头；
//   以前版本发的带「【桌宠】」开头的旧消息照样跳过，不当成新指令。
// - 收文字（text / md）、带文字的富文本，和附件（文件、图片，消息的 param 里带 file_id）；系统提示跳过。
// - 附件按上下文决定要不要马上处理（规则在前、AI 在后，尽量不多一次慢调用）：
//   · 附件带着文字（富文本里有字）：当作有具体要做的事，结合附件直接交给总管。
//   · 桌宠上一条结果在向主人要文件（30 分钟内，「发我」「贴过来」这类说法），或主人 3 分钟内刚说过「我发你」：接着那个对话直接处理。
//   · 10 分钟内没聊过：单独发来的，不回任何消息，只下载存着，记作「待用附件」。
//   · 10 分钟内聊过、又没明说：让 AI 看最近一问一答判断要不要接着处理，判断不了也当待用附件。
//   · 待用附件：主人之后发文字（不引用别的附件）时，连同那句话一起交给总管；引用了某条附件消息的，只用被引用的那个（文件删了就按编号重下）。
//     收到 3 小时后、或被某次任务用掉后就不再自动带上；用过的、过期的本地文件清掉，只留编号和原名备引用。
//   · 文字类直接读出内容，PDF、Word 用系统读出文字，图片让本机 AI 看图转述，交给总管时连同本机位置一起说明。
//     下载失败、太大（超过 30 MB 不下）、读不了的，在用到它的那次回复末尾说一句原因；主人刚发附件时不回。
//   · 附件存在数据目录的 yzj-files/<消息编号>/ 下，保留原名；日志只记下载用时、大小和结果，不记文件名和内容。
// - 多轮对话按上下文分（contextOf，文字和附件共用一套）：
//   · 引用回复了记得的消息（自己以前的指令，或桌宠发回的「收到」、结果）：一定接着那条所属的总管对话聊。
//     引用的是桌宠没处理过的旧消息：开新对话，把被引用内容的摘要带上作背景。
//   · 没引用、30 分钟内没聊过：开新对话（不调 AI）。
//   · 没引用、最近聊过：先用规则——明说换话题（「新的事」「换个话题」、打招呼）算新问题；桌宠上一条回复在问主人或要东西，算回答它；
//     开头像追问、补充（「那…」「改成…」「第二点…」「刚才…」）算接着聊。规则判断不了时，不单独调 AI：先放进最近那个对话交给总管，
//     请总管在它本来就要做的意图判断里顺带说一句是不是新问题 / 是不是接着前一个对话（topic），总管说是新的，这一轮改挂到新对话下；拿不准就接着最近那个。
//   · 单独发来的附件用同一套：上一条回复在要文件、主人刚说要发，算接着；30 分钟内没聊过，存成待用附件；其余才问一次本机 AI（接着哪个对话或不是）。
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

    var todoSource: () -> [YzjTodo] = { YzjSelfChat.memoryEnabled == nil ? YzjTodo.current() : [] }

    struct State: Codable, Equatable {
        var notified: [String]?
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
        /// 最近收到的附件（最近 50 个，用过、过期的本地文件会清掉，记录留着备引用）
        var attach: [Attach]? = nil
        /// 主人上一条文字、桌宠上一条结果（判断附件是不是接着聊用）
        var lastAsk: Turn? = nil
        var lastReply: Turn? = nil
        /// 最近几轮一问一答（判断是不是接着聊用，最近 20 轮）
        var rounds: [Round]? = nil
    }

    /// 一轮一问一答：属于哪个对话、什么时候、主人说了什么、桌宠回了什么
    struct Round: Codable, Equatable {
        var thread: String; var at: Date; var ask: String; var reply: String
    }

    /// 接话判断的结果：接着哪个对话（nil = 新问题 / 附件先存着），依据，以及要不要请总管顺带判断
    struct Context: Equatable {
        var thread: String?
        var basis: String
        /// 规则判断不了：先放进 thread 这个对话，请总管判断；prev 是前一个对话
        var askBoss = false
        var prev: String? = nil
    }

    /// 一个附件
    struct Attach: Codable, Equatable {
        /// 所在消息、文件编号、原名、大小（字节，可能不知道）
        var msg: String
        var fileId: String
        var name: String
        var size: Int? = nil
        /// 收到的时间（本机时间）
        var at: Date = Date()
        /// 下载到的本机位置；没下成功时 nil
        var path: String? = nil
        /// 没下成的原因
        var fail: String? = nil
        /// 已经被某次任务用掉
        var used: Bool = false
    }

    /// 一句话：什么时候、在哪个对话、说了什么
    struct Turn: Codable, Equatable {
        var at: Date; var thread: String; var text: String
    }

    struct Entry: Equatable {
        var id: String; var text: String?; var finished: Bool
        /// 引用回复：直接回复的那条、这串回复最开始的那条、被引用内容的摘要
        var replyTo: String? = nil
        var replyRoot: String? = nil
        var summary: String? = nil
        /// 这条消息自己带的附件（还没下载）
        var files: [Attach] = []
        /// 云之家上的发送时间（判断是不是连着发的）
        var time: Date? = nil
    }

    /// 交给总管的一件事
    struct Job {
        var text: String; var thread: String; var background: String?
        var files: [Attach]
        /// 附件是之前单独发来、这次自动带上的
        var stashed = false
        /// 请总管顺带判断是不是新问题时的说明，和前一个对话
        var judge: String? = nil
        var prev: String? = nil
    }

    /// 附件的几个时限
    static let pendingTTL: TimeInterval = 3 * 3600
    static let askWindow: TimeInterval = 30 * 60
    static let announceWindow: TimeInterval = 3 * 60
    /// 这么久之内聊过才算「最近聊过」
    static let talkWindow: TimeInterval = 30 * 60
    static let maxDownload = 30 * 1024 * 1024
    static let maxInline = 20000
    /// 前后这么多秒内连着发的文字和附件算同一件事
    static let joinWindow: TimeInterval = 10
    /// 文字在说附件、附件还没到时，最多等几秒（测试时调短）
    var attachWait: TimeInterval = 8
    static var filesDir: String { (Paths.home as NSString).appendingPathComponent("yzj-files") }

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
    var secretaryProbe: (String) async -> YzjSecretary = { group in
        guard YzjSelfChat.memoryEnabled == nil else { return .independent }
        return await YzjSecretary.probe(group)
    }
    private var usingSecretary = false
    private var limitedSince: Date?
    private var lastSignal: String?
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
    /// judge：请总管顺带判断是不是新问题（说明、新对话编号、前一个对话）；返回里的 topic：new = 新问题，prev = 接着前一个对话，nil = 接着这个对话
    var handler: (_ text: String, _ thread: String, _ background: String?, _ files: String?, _ judge: (note: String, newId: String, prev: String?)?,
                  _ long: @escaping @MainActor () -> Void) async -> (ok: Bool, text: String, topic: String?) = { text, thread, bg, files, j, long in
        await AssistantStore.shared.runExternal(text, source: "yzj", thread: thread, background: bg, files: files,
                                                judge: j?.note, retag: j.map { j in { tp in tp == "new" ? j.newId : tp == "prev" ? j.prev : nil } }, onLong: long)
    }
    /// 现在几点（测试时拨快，看过期）
    var now: () -> Date = { Date() }
    /// 单独发来的附件判断不了时问 AI：给最近一两个对话的最后几轮和附件名，回 A（接着最近那个）、B（接着前一个）、否（测试时换成假的）
    var judge: (_ prompt: String) async -> String? = { p in
        guard let o = await AIRunner.ask(p, tools: ["fs_read"], cwd: AI.dir("yzj"), timeout: 60, feature: .attachment), o.problem == nil, !o.timedOut else { return nil }
        let t = o.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if t.hasPrefix("A") { return "A" }
        if t.hasPrefix("B") { return "B" }
        if t.hasPrefix("否") || t.hasPrefix("NO") { return "否" }
        return nil
    }
    /// 图片让本机 AI 看图转述（测试时换成假的）：成功返回转述，失败返回原因
    var seeImage: (_ path: String) async -> Result<String, AIError> = { path in
        let name = (path as NSString).lastPathComponent
        let p = "读一下当前目录里的图片文件「\(name)」，把图里的内容完整转述出来：有文字的照原样抄出文字，截图写清楚界面上有什么、哪里有报错或标红。只输出转述，不要别的话。"
        guard let o = await AIRunner.ask(p, tools: ["fs_read"], cwd: (path as NSString).deletingLastPathComponent, timeout: 180, feature: .image) else { return .failure(AIError(msg: AIPrefs.noneMsg)) }
        if o.timedOut { return .failure(AIError(msg: "看图超过 3 分钟没看完")) }
        if let e = o.problem { return .failure(AIError(msg: e)) }
        return .success(o.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static var file: String { (Paths.home as NSString).appendingPathComponent("yzj-self.json") }

    init() { load() }

    // MARK: 开关

    /// 主人的开关（默认关）
    var switchOn: Bool {
        get { Self.memoryEnabled ?? UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            let old = switchOn
            if Self.memoryEnabled != nil { Self.memoryEnabled = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
            if newValue && !old { needsFresh = true }
            objectWillChange.send()
            refresh()
        }
    }
    /// 真正开着：开关开、yzj-cli 这个外部工具也开着
    var active: Bool { switchOn && ToolSwitch.isOn("yzj-cli") }

    /// 关过一次、再打开时要从那一刻往后收（关着期间发的不补）
    private var needsFresh = false
    /// 正在交给总管做的那几条（关掉时让它做完，排队里其余的不再做）
    private var inFlight: [String] = []

    /// 再打开时：忘掉游标和排队，下一次读以当时最后一条为起点
    func restartFromNow() {
        needsFresh = false
        state.cursor = nil; fetchCursor = nil
        pending.removeAll()
        queued = 0
        save()
        YzjLog.write("重新打开：从现在起收新消息，关着期间发的不补")
    }

    /// 关掉时：排队里还没开始做的丢掉，正在做的让它做完
    private func dropQueued() {
        let n = pending.filter { !$0.finished && !inFlight.contains($0.id) }.count
        pending.removeAll { !$0.finished && !inFlight.contains($0.id) }
        queued = 0
        if n > 0 { YzjLog.write("关掉：排队里没开始的 \(n) 条不做了") }
    }

    /// 开关或外部工具变了：马上开始或停下
    func refresh() {
        if active {
            if loop == nil {
                if needsFresh { restartFromNow() }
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
            if loop != nil { YzjLog.write("停下：开关关了"); needsFresh = true }
            loop?.cancel(); loop = nil
            usingSecretary = false; limitedSince = nil; lastSignal = nil
            dropQueued()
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
        await gated {
            guard active, !halted, !Task.isCancelled, Date() >= notBefore else { return }
            await poll()
        }
        // send 自己会取锁，必须在 poll 的锁外发。一次只发一条，避免积压时挤占收信。
        guard active, !halted, !Task.isCancelled, !problem, Date() >= notBefore,
              let gid = state.groupId, Self.isSelfChat(["groupType": 1, "groupId": gid]),
              let item = todoSource().first(where: { !(state.notified ?? []).contains($0.thread) }) else { return }
        if await send(item.message, thread: item.thread) { YzjLog.write("AI 待办已提醒") }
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
        status = working ? "在处理你发来的一条" + (queued > 0 ? "，后面还有 \(queued) 条排队" : "") : (usingSecretary
            ? "开着：通过小灵检查新消息，有变化时用云之家命令行读取"
            : "开着：独立监听，每 \(Int(Self.interval)) 秒看一次你在云之家发给自己的消息")
    }

    private func poll() async {
        // 1. 找到「自己发给自己」的对话（只在还不知道时找，最多翻 3 页最近会话）
        if state.groupId == nil {
            var found: String?
            pages: for page in 1...3 {
                switch await call(["im", "group", "recent", "--limit", "20", "--page", "\(page)"]) {
                case .failure(let f): fail(f); return
                case .success(let j):
                    guard active, !Task.isCancelled else { return }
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
                guard active, !Task.isCancelled else { return }
                guard let last = Self.sorted(Self.list(j)).last?["msgId"] as? String else { problem = false; listening(); return }
                state.cursor = last; save()
                fetchCursor = last
                problem = false
                listening()
                return
            }
        }
        // 首次打开仍用 CLI 定位边界，避免小灵的快照滞后导致补收关停期间的消息。
        let signal = await secretaryProbe(gid)
        guard active, !halted, !Task.isCancelled else { return }
        if signal == .limited {
            if limitedSince == nil { limitedSince = Date() }
            if let since = limitedSince, Date().timeIntervalSince(since) < 90 {
                status = "小灵遇到云之家限流，暂缓读取，等待同步恢复"
                return
            }
        } else { limitedSince = nil }
        let snapshot: String?
        if case .latest(let id) = signal { snapshot = id } else { snapshot = nil }
        if usingSecretary != (snapshot != nil) {
            usingSecretary = snapshot != nil
            YzjLog.write(usingSecretary ? "切换到小灵检查新消息" : "恢复独立监听")
        }
        if let id = snapshot, id == (fetchCursor ?? state.cursor) || id == lastSignal {
            lastOK = Date(); problem = false; listening()
            return
        }
        lastSignal = nil
        // 3. 从上次读到的往后读：一页 10 条，两次检查之间发了不止一页就一直往后翻，直到没有更多
        var observedSnapshot = false
        var failed: YzjFail?
        pages: for _ in 0..<Self.maxPages {
            let from = fetchCursor ?? state.cursor!
            switch await call(["im", "message", "list", "--group-id", gid, "--type", "new", "--msg-id", from, "--limit", "10"]) {
            case .failure(let f): failed = f; break pages
            case .success(let j):
                guard active, !Task.isCancelled else { return }
                var moved = false
                for m in Self.sorted(Self.list(j)) {
                    guard let id = m["msgId"] as? String, !id.isEmpty, id != from else { continue }
                    if id == snapshot { observedSnapshot = true }
                    fetchCursor = id; moved = true
                    if pending.contains(where: { $0.id == id }) { continue }
                    if state.done.contains(id) { pending.append(Entry(id: id, text: nil, finished: true)); continue }
                    let t = pick(m)
                    let fs = state.sent.contains(id) ? [] : Self.attachments(m)
                    let r = Self.reply(m)
                    let st = (m["sendTime"] as? String) ?? ""
                    pending.append(Entry(id: id, text: t, finished: t == nil && fs.isEmpty, replyTo: r.to, replyRoot: r.root, summary: r.summary, files: fs, time: YzjLog.parse(st)))
                    let lag = YzjLog.parse(st).map { "，晚了 \(Int(Date().timeIntervalSince($0).rounded()))s" } ?? ""
                    let what = t != nil ? "交给总管" + (fs.isEmpty ? "" : "（带 \(fs.count) 个附件）") : fs.isEmpty ? "跳过" : "附件 \(fs.count) 个"
                    YzjLog.write("新消息 \(id) 发送于 \(st)\(lag) \(what)")
                }
                let more = ((j["data"] as? [String: Any])?["more"] as? Bool) == true
                // 同步快照可能落后于本轮 CLI 结果。只在读到快照对应的消息并翻完页后记住它。
                if !more { lastSignal = observedSnapshot ? snapshot : nil }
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

    /// 这条要不要交给总管：要就返回文字，跳过返回 nil。富文本只取文字部分（去掉 [图片] 这类占位）
    func pick(_ m: [String: Any]) -> String? {
        let id = (m["msgId"] as? String) ?? ""
        if state.sent.contains(id) { return nil }
        let type = ((m["msgType"] as? String) ?? "").lowercased()
        var t = ((m["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if type == "richtext" {
            t = t.replacingOccurrences(of: #"\[(图片|image|文件|表情)\][^\s\[]*"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else if !Self.isText(m) { return nil }
        if t.hasPrefix("【AI待办】") { return nil }
        if t.isEmpty || t.hasPrefix(Self.legacyMark) || state.sentText.contains(t) { return nil }
        return t
    }

    /// 消息里带的附件：param（对象或 JSON 文字）里凡是带 file_id / fileId 的都算，名字取 name，大小取 size
    static func attachments(_ m: [String: Any]) -> [Attach] {
        let id = (m["msgId"] as? String) ?? ""
        var p: Any? = m["param"]
        if let s = p as? String { p = try? JSONSerialization.jsonObject(with: Data(s.utf8)) }
        var out: [Attach] = []
        func walk(_ x: Any?) {
            if let d = x as? [String: Any] {
                let fid = (d["file_id"] as? String) ?? (d["fileId"] as? String) ?? (d["fileid"] as? String) ?? ""
                if !fid.isEmpty, !out.contains(where: { $0.fileId == fid }) {
                    let size = (d["size"] as? NSNumber)?.intValue ?? Int((d["size"] as? String) ?? "")
                    var name = ((d["name"] as? String) ?? (d["fileName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    name = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
                    if name.isEmpty || name == "/" {
                        let ext = (d["ext"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "jpg"
                        name = "图片-\(fid.suffix(6)).\(ext)"
                    }
                    out.append(Attach(msg: id, fileId: fid, name: name, size: size))
                }
                for v in d.values { walk(v) }
            } else if let a = x as? [Any] { for v in a { walk(v) } }
        }
        walk(p)
        return out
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
        guard !working, active, let i0 = pending.firstIndex(where: { !$0.finished }) else { return }
        working = true
        var ids = gather(from: i0)
        inFlight = ids
        advance()
        // 刚遇到限流、登录过期的，那句提示留着，不盖掉
        if !problem && Date() >= notBefore { listening() }
        Task {
            var e = self.combine(ids)
            // 文字在说附件、附件还没到：短等一下，看附件会不会跟着到（下一次读取最多 5 秒后）
            if let t = e.text, e.files.isEmpty, e.replyTo == nil, e.replyRoot == nil, Self.mentionsFile(t), self.waiting(self.now()).isEmpty {
                let t0 = Date(), end = t0.addingTimeInterval(self.attachWait)
                var got = false
                while Date() < end, !self.halted {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    let more = self.lateFiles(after: ids, near: e.time)
                    if !more.isEmpty { ids += more; self.inFlight = ids; e = self.combine(ids); got = true; break }
                }
                YzjLog.write("等附件 \(Int(Date().timeIntervalSince(t0) * 1000))ms \(got ? "到了，合成一件事" : "没到，照常处理")")
            }
            if ids.count > 1 { YzjLog.write("连着发的 \(ids.count) 条合成一件事交给总管") }
            let job = await self.prepare(e)
            if self.halted { return }
            if let job { await self.run(e, job); for id in ids where id != e.id { self.link(id, job.thread) } }
            if self.halted { return }
            for id in ids { if let i = self.pending.firstIndex(where: { $0.id == id }) { self.pending[i].finished = true } }
            self.working = false
            self.inFlight = []
            self.tidyFiles()
            self.advance()
            if self.active && !self.problem && Date() >= self.notBefore { self.listening() }
            self.drain()
        }
    }

    /// 从排在最前面的这条起，前后 10 秒内连着发的文字和附件（最多一句文字）算同一件事
    func gather(from i0: Int) -> [String] {
        var ids = [pending[i0].id]
        var texts = pending[i0].text == nil ? 0 : 1
        var last = pending[i0].time
        var j = i0 + 1
        while j < pending.count {
            let p = pending[j]; j += 1
            if p.finished { continue }
            guard let a = last, let b = p.time, abs(b.timeIntervalSince(a)) <= Self.joinWindow else { break }
            if p.text != nil { if texts >= 1 { break }; texts += 1 }
            ids.append(p.id); last = b
        }
        return ids
    }
    /// 等附件时，排队里新来的、和这句文字前后 10 秒内的附件
    func lateFiles(after ids: [String], near t: Date?) -> [String] {
        guard let t else { return [] }
        return pending.filter { !$0.finished && !ids.contains($0.id) && $0.text == nil && !$0.files.isEmpty && $0.time.map { abs($0.timeIntervalSince(t)) <= Self.joinWindow } == true }.map(\.id)
    }
    /// 几条合成一条：用其中那句文字（没有就用第一条），附件按先后都带上
    func combine(_ ids: [String]) -> Entry {
        let es = ids.compactMap { id in pending.first { $0.id == id } }
        guard var main = es.first(where: { $0.text != nil }) ?? es.first else { return Entry(id: ids.first ?? "", text: nil, finished: true) }
        main.files = es.flatMap(\.files)
        return main
    }
    /// 文字里在说附件（这个方案、文件、截图……）
    static func mentionsFile(_ s: String) -> Bool {
        s.range(of: #"(附件|文件|文档|截图|图片|照片|表格|日志|方案|报告|材料|pdf|PDF|word|Word|excel|Excel|发你|发给你|这张图|(看|瞧)(下|一下|看)?这(个|份|张|篇))"#, options: .regularExpression) != nil
    }

    /// 想好这条要交给总管什么；单独发来、先存着的附件返回 nil（不回消息）
    private func prepare(_ e: Entry) async -> Job? {
        let t = now()
        var own: [Attach] = []
        for var a in e.files { a.at = t; await fetch(&a); remember(a); own.append(a) }
        if let text = e.text {
            // 云之家偶尔不返回发送编号，此时从引用摘要开头恢复对应轮次。
            let linked = e.replyTo.flatMap(thread(of:)) ?? e.replyRoot.flatMap(thread(of:))
            let summary = e.summary ?? ""
            if linked?.hasPrefix("todo-") == true || summary.hasPrefix("【AI待办】") {
                let th = linked ?? state.notified?.first { summary.hasPrefix("【AI待办】" + $0.suffix(10)) }
                if Self.memoryEnabled == nil {
                    Store.shared.reload(force: false)
                    let todos = AITodoStore.shared
                    todos.refresh()
                    _ = await Hub.wait(25) { !todos.refreshing }
                    if todos.refreshing {
                        _ = await send("待办刷新超时，未执行，请稍后引用原通知重试。", replyTo: e.id)
                        return nil
                    }
                }
                guard let th, let item = todoSource().first(where: { $0.thread == th }) else {
                    _ = await send("当前查不到这轮待办，可能已处理、已更新或来源暂时不可用。没有执行操作，请查看最新待办。", replyTo: e.id)
                    return nil
                }
                state.lastAsk = Turn(at: t, thread: th, text: text)
                return Job(text: text, thread: th, background: ChatQuote.prompt([item.quote]), files: own)
            }
            let c = contextOf(e, text: text, at: t)
            let th = c.thread ?? e.id
            let bg = e.replyTo != nil || e.replyRoot != nil ? resolve(e).background : nil
            var use = own, stashed = false
            if use.isEmpty, let q = (e.replyTo.flatMap(attach(of:)) ?? e.replyRoot.flatMap(attach(of:))) {
                use = [q]   // 引用了某条附件：只用被引用的那个
            } else if use.isEmpty {
                use = waiting(t); stashed = !use.isEmpty
            }
            for i in use.indices where use[i].path.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true { await fetch(&use[i]); remember(use[i]) }
            state.lastAsk = Turn(at: t, thread: th, text: text)
            var job = Job(text: text, thread: th, background: bg, files: use, stashed: stashed)
            if c.askBoss { job.judge = bossNote(cur: th, prev: c.prev); job.prev = c.prev }
            return job
        }
        guard !own.isEmpty else { return nil }
        if let th = await relate(own, at: t) {
            link(e.id, th)
            return Job(text: "（发来了附件：" + own.map { "「\($0.name)」" }.joined(separator: "、") + "）", thread: th, background: nil, files: own)
        }
        YzjLog.write("附件 \(e.id) 先存着，等说要做什么再用")
        save()
        return nil
    }

    /// 最近聊过的对话（按最后一轮从新到旧，30 分钟内）
    func recentThreads(_ t: Date) -> [String] {
        var out: [String] = []
        for r in (state.rounds ?? []).reversed() where t.timeIntervalSince(r.at) <= Self.talkWindow && !out.contains(r.thread) { out.append(r.thread) }
        return out
    }
    func lastRound(_ th: String) -> Round? { state.rounds?.last { $0.thread == th } }
    private func show(_ th: String, _ n: Int) -> String {
        (state.rounds ?? []).filter { $0.thread == th }.suffix(n).map { "主人：\(String($0.ask.prefix(300)))\n回复：\(String($0.reply.prefix(400)))" }.joined(separator: "\n")
    }
    private func log(_ c: Context, _ what: String) {
        YzjLog.write("接话判断 \(what) " + (c.thread == nil ? "新问题" : c.askBoss ? "先放进最近的对话，请总管判断" : "接着对话 \(c.thread!)") + " 依据=\(c.basis)")
    }

    /// 这句文字接着哪个对话（文字的接话判断）
    func contextOf(_ e: Entry, text: String, at t: Date) -> Context {
        let c: Context
        if let q = e.replyTo.flatMap(thread(of:)) ?? e.replyRoot.flatMap(thread(of:)) { c = Context(thread: q, basis: "规则（引用回复）") }
        else if e.replyTo != nil || e.replyRoot != nil { c = Context(thread: nil, basis: "规则（引用了没处理过的旧消息）") }
        else {
            let rec = recentThreads(t)
            if let cur = rec.first, let r = lastRound(cur) {
                if Self.newTopic(text) { c = Context(thread: nil, basis: "规则（明说换话题）") }
                else if Self.asksForInput(r.reply) { c = Context(thread: cur, basis: "规则（回答桌宠的提问）") }
                else if Self.followsUp(text) { c = Context(thread: cur, basis: "规则（追问 / 补充）") }
                else { c = Context(thread: cur, basis: "AI（总管顺带判断）", askBoss: true, prev: rec.count > 1 ? rec[1] : nil) }
            } else { c = Context(thread: nil, basis: "规则（30 分钟内没聊过）") }
        }
        log(c, "文字")
        return c
    }

    /// 请总管顺带判断的说明
    func bossNote(cur: String, prev: String?) -> String {
        var n = "（判断接话：主人这句没有引用回复，桌宠先把它放进了最近的这个对话。照常回答或分派；"
            + "如果这句和这个对话前面的内容无关、是个新问题，在你输出的 JSON 里加 \"topic\":\"new\""
            + (prev != nil ? "；如果是接着下面「前一个对话」聊的，加 \"topic\":\"prev\"" : "")
            + "；接着这个对话就不用加。拿不准就当接着这个对话。）\n"
        n += "这个对话最近几轮：\n" + show(cur, 2) + "\n"
        if let p = prev { n += "前一个对话最后一轮：\n" + show(p, 1) + "\n" }
        return n
    }

    /// 单独发来的附件是不是接着前面那件事：是就返回那个对话（附件的接话判断，和文字同一套上下文）
    func relate(_ own: [Attach], at t: Date) async -> String? {
        let rec = recentThreads(t)
        if let cur = rec.first, let r = lastRound(cur), Self.asksForFile(r.reply) {
            log(Context(thread: cur, basis: "规则（上一条回复在要文件）"), "附件"); return cur
        }
        if let a = state.lastAsk, t.timeIntervalSince(a.at) <= Self.announceWindow, Self.announcesFile(a.text) {
            log(Context(thread: a.thread, basis: "规则（刚说过要发文件）"), "附件"); return a.thread
        }
        guard let cur = rec.first else { log(Context(thread: nil, basis: "规则（30 分钟内没聊过），先存着"), "附件"); return nil }
        let prev = rec.count > 1 ? rec[1] : nil
        let names = own.map { "「\($0.name)」" }.joined(separator: "、")
        var p = "主人在和 AI 助手聊天，刚刚单独发来附件 \(names)，没有附带文字。\n最近的对话 A：\n\(show(cur, 2))\n"
        if let pv = prev { p += "前一个对话 B：\n\(show(pv, 1))\n" }
        p += "\n判断这个附件是不是用来接着某个对话的：只有那件事明显在等主人提供文件或材料才能继续（比如助手让主人发文件、主人说马上发），才算接着。"
            + "接着 A 回答「A」" + (prev != nil ? "，接着 B 回答「B」" : "") + "，都不是或看不出要拿它做什么回答「否」。只回一个词。"
        let t0 = Date()
        let r = await judge(p)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let th: String? = r == "A" ? cur : r == "B" ? prev : nil
        log(Context(thread: th, basis: "AI（\(r ?? "没判断出来")，\(ms)ms）" + (th == nil ? "，先存着" : "")), "附件")
        return th
    }

    /// 明说换话题、打招呼
    static func newTopic(_ s: String) -> Bool {
        s.range(of: #"^\s*(新的事|新问题|新任务|另一件事|另外一件事|换个话题|换个事|别的事|问个别的|再问个别的|顺便问|你好|您好|在吗|hi\b|hello)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// 开头像追问、补充、指着前面说
    static func followsUp(_ s: String) -> Bool {
        s.range(of: #"^\s*(那|还有|再|改成|换成|改为|其中|它|这些|那些|上面|刚才|刚刚|继续|接着|然后|好的|好|可以|行|嗯|对|不对|不是|是的|算了|为什么|为啥|所以|就按|就用|按这个|第[一二三四五六七八九十0-9])"#, options: .regularExpression) != nil
            || s.range(of: #"(刚才|上面说|前面说|你说的|你刚|这几条|那几条|那条|第[一二三四五六七八九十0-9]+(点|条|个|项))"#, options: .regularExpression) != nil
    }
    /// 桌宠的回复在问主人、要东西
    static func asksForInput(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix("？") || t.hasSuffix("?") { return true }
        return asksForFile(t) || t.range(of: #"(要不要|是否需要|你想|你要哪|哪一个|哪个|选哪|请确认|确认一下|告诉我|请提供|请说明|请补充)"#, options: .regularExpression) != nil
    }

    /// 桌宠回复里在向主人要文件
    static func asksForFile(_ s: String) -> Bool {
        s.range(of: #"(发我|发给我|发过来|发来|贴过来|贴给我|贴上来|传过来|传给我|上传|发一下|发下|发一份|发张|截个图|截图发|把[^。，,\n]{0,16}(文件|附件|图片|截图|文档|方案|表格|日志)[^。，,\n]{0,8}(发|贴|传|给))"#, options: .regularExpression) != nil
    }
    /// 主人说马上要发文件
    static func announcesFile(_ s: String) -> Bool {
        s.range(of: #"(我发你|发你|给你发|我来发|马上发|等下发|下面这个|发给你|附件|这个文件|这张图|截图)"#, options: .regularExpression) != nil
    }

    /// 某条消息（附件消息）的附件
    func attach(of msg: String) -> Attach? { state.attach?.last { $0.msg == msg } }
    /// 现在还能自动带上的待用附件
    func waiting(_ t: Date) -> [Attach] {
        (state.attach ?? []).filter { !$0.used && t.timeIntervalSince($0.at) <= Self.pendingTTL }
    }
    private func remember(_ a: Attach) {
        if state.attach == nil { state.attach = [] }
        if let i = state.attach?.firstIndex(where: { $0.msg == a.msg && $0.fileId == a.fileId }) { state.attach?[i] = a } else { state.attach?.append(a) }
        while (state.attach?.count ?? 0) > 50, let o = state.attach?.removeFirst() { if let p = o.path { Self.removeFile(p) } }
    }
    private func markUsed(_ fs: [Attach]) {
        for f in fs { if let i = state.attach?.firstIndex(where: { $0.msg == f.msg && $0.fileId == f.fileId }) { state.attach?[i].used = true } }
    }
    /// 用过的、过期的本地文件清掉（记录留着，引用时按编号重下）
    func tidyFiles() {
        let t = now()
        guard var l = state.attach else { return }
        var changed = false
        for i in l.indices {
            guard let p = l[i].path, l[i].used || t.timeIntervalSince(l[i].at) > Self.pendingTTL else { continue }
            Self.removeFile(p); l[i].path = nil; changed = true
        }
        if changed { state.attach = l; save() }
    }
    static func removeFile(_ p: String) {
        let fm = FileManager.default
        try? fm.removeItem(atPath: p)
        let d = (p as NSString).deletingLastPathComponent
        if d.hasPrefix(filesDir), (try? fm.contentsOfDirectory(atPath: d))?.isEmpty == true { try? fm.removeItem(atPath: d) }
    }

    /// 下载一个附件到 yzj-files/<消息编号>/原名。太大的不下；日志只记用时、大小和结果
    func fetch(_ a: inout Attach) async {
        if let s = a.size, s > Self.maxDownload {
            a.fail = "有 \(Self.mb(s))，超过 \(Self.mb(Self.maxDownload)) 的上限，没下载"; a.path = nil
            YzjLog.write("附件下载 跳过 大小=\(s) 原因=太大"); return
        }
        let dir = (Self.filesDir as NSString).appendingPathComponent(a.msg)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let dest = (dir as NSString).appendingPathComponent(a.name)
        let t0 = Date()
        let o = await exec(["file", "download", "--id", a.fileId, "--output", dir + "/", "--overwrite"], 60)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        // 命令行可能用别的名字落盘：认目录里唯一的那个文件
        var got: String? = FileManager.default.fileExists(atPath: dest) ? dest : nil
        if got == nil, let l = try? FileManager.default.contentsOfDirectory(atPath: dir), l.count == 1 { got = (dir as NSString).appendingPathComponent(l[0]) }
        guard let o, o.code == 0, !o.timedOut, let path = got else {
            let why: String
            if o == nil { why = "本机没有 yzj-cli" }
            else if o!.timedOut { why = "下载超过 60 秒没下完" }
            else {
                switch Self.classify(code: o!.code, out: o!.out, err: o!.err) {
                case .failure(.rateLimit): why = "云之家说请求太频繁"
                case .failure(.auth): why = "云之家登录过期了"
                case .failure(.other(let m)): why = m
                default: why = "没拿到文件"
                }
            }
            a.fail = "下载失败（\(why)）"; a.path = nil
            YzjLog.write("附件下载 \(ms)ms 失败：\(why.replacingOccurrences(of: "\n", with: " ").prefix(80))")
            return
        }
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue ?? 0
        a.path = path; a.fail = nil; a.size = size
        YzjLog.write("附件下载 \(ms)ms 成功 大小=\(size)")
    }
    static func mb(_ n: Int) -> String { n >= 1024 * 1024 ? String(format: "%.1f MB", Double(n) / 1048576) : "\(max(1, n / 1024)) KB" }

    static let textExt: Set<String> = ["md", "markdown", "txt", "text", "log", "json", "csv", "tsv", "yaml", "yml", "xml", "html", "htm", "css", "js", "ts", "tsx", "jsx",
                                       "swift", "py", "java", "kt", "go", "rs", "c", "h", "cpp", "m", "sh", "sql", "ini", "conf", "toml", "properties", "vue", "php", "rb", "diff", "patch"]
    static let imageExt: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff"]
    static let docExt: Set<String> = ["doc", "docx", "rtf", "odt"]

    /// 读出附件内容：文字类直接读，PDF / Word 用系统读文字，图片让 AI 看图转述；读不了返回原因
    func read(_ a: Attach) async -> Result<String, AIError> {
        guard let p = a.path else { return .failure(AIError(msg: a.fail ?? "没下载到")) }
        let ext = (a.name as NSString).pathExtension.lowercased()
        let url = URL(fileURLWithPath: p)
        if Self.imageExt.contains(ext) {
            let t0 = Date()
            let r = await seeImage(p)
            YzjLog.write("附件看图 \(Int(Date().timeIntervalSince(t0) * 1000))ms \((try? r.get()) != nil ? "成功" : "失败")")
            return r.flatMap { $0.isEmpty ? .failure(AIError(msg: "AI 没看出内容")) : .success($0) }
        }
        if ext == "pdf" {
            guard let s = PDFDocument(url: url)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return .failure(AIError(msg: "PDF 里读不出文字（可能是扫描件）")) }
            return .success(s)
        }
        if Self.docExt.contains(ext) {
            guard let s = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return .failure(AIError(msg: "Word 文档读不出文字")) }
            return .success(s)
        }
        guard let d = FileManager.default.contents(atPath: p) else { return .failure(AIError(msg: "本机文件打不开")) }
        if Self.textExt.contains(ext) || (d.count < 1_000_000 && !d.contains(0)), let s = String(data: d, encoding: .utf8) { return .success(s) }
        return .failure(AIError(msg: "这类文件（.\(ext.isEmpty ? "无扩展名" : ext)）AI 读不了内容"))
    }

    /// 给总管的附件说明，和要在回复末尾说的原因
    func describe(_ fs: [Attach], stashed: Bool) async -> (note: String?, problems: [String]) {
        guard !fs.isEmpty else { return (nil, []) }
        var note = stashed ? "（主人之前单独发来了附件，可能就是这句话要处理的；用不上就不管）\n" : "（主人这次带了附件）\n"
        var problems: [String] = []
        var budget = Self.maxInline * 2
        for a in fs {
            switch await read(a) {
            case .success(let s):
                let cut = min(Self.maxInline, max(0, budget))
                budget -= s.count
                let body = s.count > cut ? String(s.prefix(cut)) + "\n……（后面还有 \(s.count - cut) 字没放进来）" : s
                note += "- 附件「\(a.name)」，本机位置：\(a.path ?? "")，内容：\n<<<\n\(body)\n>>>\n"
                if s.count > cut { problems.append("「\(a.name)」太长，只看了前 \(cut) 字") }
            case .failure(let e):
                note += "- 附件「\(a.name)」" + (a.path.map { "，本机位置：\($0)" } ?? "") + "：桌宠读不出内容（\(e.msg)）\n"
                problems.append("「\(a.name)」\(e.msg)")
            }
        }
        note += "需要附件内容的，交给 bot 时把要点或本机位置写进 task 里（bot 看不到附件）。\n"
        return (note, problems)
    }

    /// 交给总管、把结果发回去
    private func run(_ e: Entry, _ job: Job) async {
        let th = job.thread
        link(e.id, th)
        markUsed(job.files)
        save()
        let (filesNote, problems) = await describe(job.files, stashed: job.stashed)
        if halted { return }
        if !job.files.isEmpty { YzjLog.write("附件 \(job.files.count) 个随这条交给总管\(job.stashed ? "（之前存着的）" : "")，读不了 \(problems.count) 个") }
        // 「收到，处理中」最多发一次：总管判断要转交耗时的，或兜底时间到了还没做完
        let ack = AckOnce()
        let fire: @MainActor (String) -> Void = { why in
            guard !ack.fired, !self.halted else { return }
            ack.fired = true
            YzjLog.write("先回处理中 原因=\(why)")
            ack.task = Task { if await self.send(Self.ackText, replyTo: e.id, thread: th) { ack.id = self.lastSent } }
        }
        let delay = self.ackDelay
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if !Task.isCancelled { fire("超过\(Int(delay))秒") }
        }
        let r = await self.handler(job.text, th, job.background, filesNote, job.judge.map { ($0, e.id, job.prev) }) { fire("总管判断要转交") }
        timer.cancel()
        await ack.task?.value
        if self.halted { return }
        // 总管顺带判断：新问题 / 接着前一个对话，这一轮（主人这句、先回的「收到」）改挂过去
        var th2 = th
        if job.judge != nil {
            th2 = r.topic == "new" ? e.id : r.topic == "prev" ? (job.prev ?? th) : th
            YzjLog.write("接话判断 总管说 " + (r.topic == "new" ? "新问题" : r.topic == "prev" ? "接着前一个对话 \(th2)" : "接着对话 \(th)") + " 依据=AI（总管顺带判断）")
            if th2 != th { link(e.id, th2); if let a = ack.id { link(a, th2) }; state.lastAsk?.thread = th2 }
        }
        var body = Self.fit(r.ok ? r.text : "没做成：" + r.text)
        if !problems.isEmpty { body += "\n\n（附件：" + problems.joined(separator: "；") + "）" }
        _ = await self.send(body, md: Self.looksMarkdown(body), replyTo: e.id, thread: th2)
        state.lastReply = Turn(at: now(), thread: th2, text: r.text)
        var rs = state.rounds ?? []
        rs.append(Round(thread: th2, at: now(), ask: job.text, reply: r.text))
        state.rounds = Array(rs.suffix(20))
        save()
    }

    @MainActor final class AckOnce { var fired = false; var task: Task<Void, Never>? = nil; var id: String? = nil }
    /// 最近一次发成功的消息编号
    private(set) var lastSent: String?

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
        var replyTo = replyTo
        for _ in 0..<4 {
            // 在锁外面等限流：等的时候不占锁
            let wait = notBefore.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            let r: Result<[String: Any], YzjFail> = await gated {
                if Task.isCancelled { return .failure(.other("已取消")) }
                var args = ["im", "message", "send", "--group-id", gid, "--msg-type", md ? "md" : "text", "--content", text]
                if let rt = replyTo { args += ["--reply-msg-id", rt] }
                let r = await call(args)
                state.sentText.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                if case .success = r, let th = thread, th.hasPrefix("todo-"), replyTo == nil, text.hasPrefix("【AI待办】") {
                    state.notified = Array(((state.notified ?? []) + [th]).suffix(2000))
                }
                if case .success(let j) = r, let id = Self.findMsgId(j) {
                    lastSent = id
                    state.sent.append(id)
                    if let th = thread { link(id, th) }
                }
                save()
                return r
            }
            switch r {
            case .success: return true
            case .failure(.rateLimit): continue
            // 引用附件消息发不出去时（云之家可能不让引用文件），不引用再发一次
            case .failure(.other) where replyTo != nil: replyTo = nil; continue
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
