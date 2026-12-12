import AppKit
import Foundation

// MARK: - 云之家未读总结
// 每 5 分钟用本机 yzj-cli（只读）拉一次最近会话，只看同事私聊和群（groupType 1、2），
// 有新未读的会话拉最近几条消息，一次交给本机 Kiro 写一两句总结。没变化的会话沿用上次的总结。
// 只调用这几条只读命令：im group recent、im message list、whoami、contact user get。绝不发消息、撤回、建群，也不加 --yes。
// 聊天原文不写进日志；本机缓存里只存总结和每个会话最后一句。

struct YzjConv: Codable, Identifiable, Equatable {
    var groupId: String
    var name: String
    var type: Int              // 1 私聊，2 群
    var unread: Int
    var lastMsgId: String
    var lastTime: String       // 最后一条的发送时间（云之家给的文字，如 2026-12-12 15:20:55.555）
    var lastText: String       // 最后一句（AI 总结失败时显示它；免打扰的群是 @我 的那句）
    var summary: String?       // AI 写的一两句总结；nil 表示还没有或失败了
    var atMe: Bool             // 这些未读里有人 @我
    var needReply: Bool        // AI 判断要我回复或处理
    var aiFailed: Bool
    var muted: Bool? = nil     // 主人标了免打扰：只看 @我
    var hidden: Bool? = nil    // 免打扰且没人 @我：不出卡片（留着是为了下一轮没变化时不再拉）
    var id: String { groupId }
    var isMuted: Bool { muted ?? false }
    var isHidden: Bool { hidden ?? false }
    var atKey: String { "\(groupId)|\(lastMsgId)" }
}

/// 页签顶上的「现在要你知道的」
struct YzjDigest: Codable, Equatable {
    struct Todo: Codable, Equatable { var who: String; var what: String; var place: String }
    var todo: [Todo]
    var info: [String]
    var rest: String
    var isEmpty: Bool { todo.isEmpty && info.isEmpty }
}

/// 最近会话里的群（免打扰设置列表用）
struct YzjGroup: Codable, Equatable, Identifiable { var id: String; var name: String }

struct YzjCache: Codable {
    var updated: Date?
    var convs: [YzjConv]
    var seenAt: [String]       // 已经在页签里看过的 @我（会话|最后一条）
    var names: [String: String]
    var myOpenId: String?
    var myName: String?
    var digest: YzjDigest? = nil
    var groups: [YzjGroup]? = nil
}

/// 免打扰名单：主人在桌宠里自己标（云之家不给这个设置），单独一个文件，清缓存也不丢
struct YzjMute: Codable {
    var muted: [String] = []
    var reviewed: [String] = []   // 标过（开或关都算）的群；没标过的在设置里排前面、标「新」
}

enum YzjIssue: Equatable {
    case auth                   // 登录过期
    case rateLimit              // 限流，这轮跳过
    case missing                // 本机没装 yzj-cli
    case other(String)

    var text: String {
        switch self {
        case .auth: "云之家登录已过期，在终端运行 yzj-cli auth login"
        case .rateLimit: "云之家限流了，这轮跳过，5 分钟后再试"
        case .missing: "本机没找到 yzj-cli，装好后会自动开始总结"
        case .other(let m): "这轮没拉到云之家：" + m
        }
    }
}

// MARK: yzj-cli 调用（只读白名单）

enum YzjCLI {
    enum Fail: Error { case auth, rateLimit, missing, other(String) }

    static func path() -> String? {
        let h = NSHomeDirectory()
        let fixed = ["\(h)/.hermes/node/bin/yzj-cli", "\(h)/.local/bin/yzj-cli", "/opt/homebrew/bin/yzj-cli", "/usr/local/bin/yzj-cli"]
        if let p = fixed.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return p }
        return loginShellPath
    }
    /// 固定位置都没有时，问一次登录 shell 的 which（GUI 应用拿不到终端的 PATH）
    private static let loginShellPath: String? = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "command -v yzj-cli"]
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: s) ? s : nil
    }()

    /// 只允许这几种子命令
    private static let allowed: Set<String> = ["im group recent", "im message list", "whoami", "contact user get"]

    static func run(_ args: [String]) async -> Result<[String: Any], Fail> {
        guard let exe = path() else { return .failure(.missing) }
        let head = args.prefix(while: { !$0.hasPrefix("-") }).joined(separator: " ")
        guard allowed.contains(head), !args.contains("--yes") else { return .failure(.other("不允许的命令")) }
        // yzj-cli 是 node 脚本：把它所在目录（里面有 node）放进 PATH
        let dir = (exe as NSString).deletingLastPathComponent
        var env = ActionProc.env()
        env["PATH"] = dir + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        let o = await ActionProc.run(exe, args, cwd: NSHomeDirectory(), env: env, timeout: 40)
        if o.timedOut { return .failure(.other("云之家 40 秒没响应")) }
        let outJ = try? JSONSerialization.jsonObject(with: o.out) as? [String: Any]
        let errJ = try? JSONSerialization.jsonObject(with: o.err) as? [String: Any]
        let e = (errJ?["error"] ?? outJ?["error"]) as? [String: Any]
        let type = e?["type"] as? String, sub = e?["subtype"] as? String
        let code = (e?["code"] as? NSNumber)?.intValue ?? 0
        if o.code == 3 || type == "authentication" || code == 10000400 || code == 93001 { return .failure(.auth) }
        if sub == "rate_limit" { return .failure(.rateLimit) }
        if o.code == 0, let j = outJ, (j["success"] as? Bool) != false { return .success(j) }
        return .failure(.other((e?["message"] as? String).map { String($0.prefix(80)) } ?? "退出码 \(o.code)"))
    }
}

// MARK: 一轮的逻辑（不碰界面，方便核对）

struct YzjMsg { var from: String; var text: String; var time: String; var atMe: Bool }

enum YzjEngine {
    struct Round {
        var convs: [YzjConv]; var names: [String: String]; var myOpenId: String?; var myName: String?
        var digest: YzjDigest?; var groups: [YzjGroup]; var aiCalls: Int; var fetched: Int; var aiFailed: Bool
    }

    static func shortText(_ m: [String: Any]) -> String {
        let t = (m["msgType"] as? String) ?? "text"
        let c = (m["content"] as? String) ?? ""
        switch t {
        case "text": return String(c.replacingOccurrences(of: "\n", with: " ").prefix(300))
        case "image": return "[图片]"
        case "file": return "[文件]"
        case "voice": return "[语音]"
        case "video": return "[视频]"
        default:
            let s = c.replacingOccurrences(of: "\n", with: " ")
            return s.isEmpty || s.hasPrefix("{") ? "[\(t)]" : String(s.prefix(200))
        }
    }

    /// 消息里 @ 的人有我（按 openId 对上；对不上时再看正文里有没有「@我的名字」）。@所有人 不算
    static func isAtMe(_ m: [String: Any], me: String?, myName: String?) -> Bool {
        if let me, let p = m["param"] as? [String: Any], let desc = p["desc"] as? [[String: Any]],
           desc.contains(where: { ($0["type"] as? String) == "at" && ($0["data"] as? String) == me }) { return true }
        if let n = myName, !n.isEmpty, ((m["content"] as? String) ?? "").contains("@" + n) { return true }
        return false
    }

    /// 免打扰的群只留 @我 的那几条和前后各 3 条
    static func atContext(_ msgs: [YzjMsg]) -> [YzjMsg] {
        var keep = Set<Int>()
        for (i, m) in msgs.enumerated() where m.atMe { for k in max(0, i - 3)...min(msgs.count - 1, i + 3) { keep.insert(k) } }
        return msgs.indices.filter { keep.contains($0) }.map { msgs[$0] }
    }

    /// 跑一轮。prev 是上一轮的结果（沿用没变化的会话），muted 是免打扰名单，ai 为 nil 时用本机 Kiro
    @MainActor static func round(prev: YzjCache, muted: Set<String>, ai: DigestAI? = nil) async -> Result<Round, YzjCLI.Fail> {
        var me = prev.myOpenId, myName = prev.myName
        if me == nil, case .success(let j) = await YzjCLI.run(["whoami"]), let d = j["data"] as? [String: Any] {
            me = d["openId"] as? String; myName = d["name"] as? String
        }
        // 1. 最近会话，最多 3 页，每页 20
        var raw: [[String: Any]] = []
        pages: for page in 1...3 {
            switch await YzjCLI.run(["im", "group", "recent", "--limit", "20", "--page", "\(page)"]) {
            case .failure(let f): return .failure(f)
            case .success(let j):
                let d = j["data"] as? [String: Any] ?? [:]
                raw += (d["list"] as? [[String: Any]]) ?? []
                if (d["more"] as? Bool) != true { break pages }
            }
        }
        let old = Dictionary(prev.convs.map { ($0.groupId, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>(), list: [YzjConv] = [], groups: [YzjGroup] = []
        for g in raw {
            guard let gid = g["groupId"] as? String, !gid.isEmpty, !seen.contains(gid) else { continue }
            seen.insert(gid)
            let type = (g["groupType"] as? NSNumber)?.intValue ?? 0, unread = (g["unreadCount"] as? NSNumber)?.intValue ?? 0
            let name = (g["groupName"] as? String) ?? "未命名会话"
            if type == 2 { groups.append(YzjGroup(id: gid, name: name)) }
            guard type == 1 || type == 2, unread > 0 else { continue }
            let last = g["lastMsg"] as? [String: Any] ?? [:]
            let lastId = (g["lastMsgId"] as? String) ?? (last["msgId"] as? String) ?? ""
            let mu = type == 2 && muted.contains(gid)
            var c = YzjConv(groupId: gid, name: name, type: type, unread: unread, lastMsgId: lastId,
                            lastTime: (g["lastMsgSendTime"] as? String) ?? "", lastText: shortText(last), summary: nil, atMe: false, needReply: false, aiFailed: false,
                            muted: mu, hidden: nil)
            // 未读数、最后一条、免打扰都没变，就沿用上次的结果（免打扰且没 @我 的，上次就是「不出卡片」）
            if let o = old[gid], o.unread == unread, o.lastMsgId == lastId, o.isMuted == mu, o.summary != nil || o.isHidden {
                c = o
            }
            list.append(c)
        }
        // 2. 有变化的会话拉未读消息
        var names = prev.names
        var batch: [(idx: Int, msgs: [YzjMsg])] = []
        for (i, c) in list.enumerated() where c.summary == nil && !c.isHidden {
            switch await YzjCLI.run(["im", "message", "list", "--group-id", c.groupId, "--type", "newest", "--limit", "\(min(c.unread, 20))"]) {
            case .failure(.auth): return .failure(.auth)
            case .failure(.rateLimit): return .failure(.rateLimit)
            case .failure: list[i].aiFailed = true; continue
            case .success(let j):
                let ms = ((j["data"] as? [String: Any])?["list"] as? [[String: Any]]) ?? []
                var msgs = ms.map { m in YzjMsg(from: (m["fromOpenId"] as? String) ?? "", text: shortText(m), time: (m["sendTime"] as? String) ?? "", atMe: isAtMe(m, me: me, myName: myName)) }
                list[i].atMe = msgs.contains { $0.atMe }
                if c.isMuted {
                    // 免打扰：没人 @我 就整个忽略，不交给 AI；有 @我 只给 @我 那几条和上下文
                    guard list[i].atMe else { list[i].hidden = true; continue }
                    msgs = atContext(msgs)
                    if let a = msgs.last(where: \.atMe) { list[i].lastText = a.text }
                } else if let l = msgs.last { list[i].lastText = l.text }
                batch.append((i, msgs))
            }
        }
        // 3. 发消息的人名（一次最多 50 个，机器人的 openId 不查）
        let unknown = Array(Set(batch.flatMap { $0.msgs.map(\.from) }).filter { !$0.isEmpty && names[$0] == nil && !$0.hasPrefix("BOT-") && $0 != me })
        for chunk in stride(from: 0, to: unknown.count, by: 50).map({ Array(unknown[$0..<min($0 + 50, unknown.count)]) }) {
            var args = ["contact", "user", "get"]
            for id in chunk { args += ["--open-id", id] }
            if case .success(let j) = await YzjCLI.run(args), let l = (j["data"] as? [String: Any])?["list"] as? [[String: Any]] {
                for u in l { if let id = u["openId"] as? String, let n = u["name"] as? String { names[id] = n } }
            }
        }
        // 4. 一次交给 AI：有变化的会话出总结，再把所有要显示的会话合成顶部那段
        let visible = list.indices.filter { !list[$0].isHidden }
        var calls = 0, digest = prev.digest, failed = false
        let changedSet = Set(batch.map(\.idx))
        let visibleChanged = Set(visible.map { list[$0].groupId }) != Set(prev.convs.filter { !$0.isHidden }.map(\.groupId))
        if !batch.isEmpty || visibleChanged || digest == nil {
            if visible.isEmpty {
                digest = YzjDigest(todo: [], info: [], rest: "")
            } else {
                calls = 1
                let prompt = makePrompt(changed: batch.map { (list[$0.idx], $0.msgs) },
                                        kept: visible.filter { !changedSet.contains($0) }.map { list[$0] },
                                        names: names, me: me, myName: myName)
                let res = await (ai ?? DigestEngine.kiroAI)(prompt)
                var parsed: (items: [String: (String, Bool)], digest: YzjDigest?) = ([:], nil)
                if case .success(let text) = res { parsed = parse(text) }
                for (k, b) in batch.enumerated() {
                    if let (s, r) = parsed.items["c\(k + 1)"], !s.isEmpty { list[b.idx].summary = s; list[b.idx].needReply = r; list[b.idx].aiFailed = false }
                    else { list[b.idx].aiFailed = true }
                }
                if let d = parsed.digest { digest = d } else { failed = true }
            }
        }
        return .success(Round(convs: list, names: names, myOpenId: me, myName: myName, digest: digest, groups: groups,
                              aiCalls: calls, fetched: batch.count, aiFailed: failed))
    }

    static func makePrompt(changed: [(YzjConv, [YzjMsg])], kept: [YzjConv], names: [String: String], me: String?, myName: String?) -> String {
        var arr: [[String: Any]] = []
        for (k, (c, msgs)) in changed.enumerated() {
            arr.append(["id": "c\(k + 1)", "会话": c.name, "类型": c.type == 1 ? "私聊" : (c.isMuted ? "免打扰的群（只给了 @我 的几条和上下文）" : "群"),
                        "消息": msgs.map { m -> [String: Any] in
                            let who = m.from == me ? "我" : (m.from.hasPrefix("BOT-") ? "机器人" : (names[m.from] ?? "某同事"))
                            return ["谁": who, "时间": String(m.time.prefix(16)), "内容": m.text, "@我": m.atMe]
                        }])
        }
        let keptArr: [[String: Any]] = kept.map { ["会话": $0.name, "类型": $0.type == 1 ? "私聊" : "群", "已有总结": $0.summary ?? ("最后一句：" + $0.lastText), "@我": $0.atMe] }
        let d1 = (try? JSONSerialization.data(withJSONObject: arr, options: [.sortedKeys])) ?? Data()
        let d2 = (try? JSONSerialization.data(withJSONObject: keptArr, options: [.sortedKeys])) ?? Data()
        return """
        你是我的云之家消息助手。我叫「\(myName ?? "我")」。下面是云之家里我还没读的消息。
        只做总结，不要调用任何工具，不要回复任何人。不要报消息条数，我要的是内容。
        A 组是有新消息的会话（带原文），B 组是没变化的会话（带上次的总结）。
        1. 给 A 组每个会话写一两句中文总结（不超过 60 字）：谁在说什么、有没有要我回复或处理的事。私聊默认是在跟我说话。
           免打扰的群只总结 @我 的那件事。needReply：有人在问我、请我处理或等我答复时为 true，纯通知、闲聊、机器人播报为 false。
        2. 再把 A、B 两组合起来，写一段「现在要我知道的」：
           todo：要我回复或处理的事，每条写谁（who）、什么事（what，一句话）、在哪个会话（place）；没有就是空数组。
           info：值得我知道、但不用我做什么的消息，每条一句话，最多 5 条；没有就是空数组。
           rest：一句话说其余会话是什么（如「其余 4 个群是闲聊和机器人通知，没有要你做的」）；没有其余的就写空字符串。
        只输出一个 JSON 对象，不要别的文字，格式：
        {"items":[{"id":"c1","summary":"……","needReply":true}],"todo":[{"who":"张三","what":"……","place":"……"}],"info":["……"],"rest":"……"}

        A 组：\(String(decoding: d1, as: UTF8.self))
        B 组：\(String(decoding: d2, as: UTF8.self))
        """
    }

    static func parse(_ text: String) -> (items: [String: (String, Bool)], digest: YzjDigest?) {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b,
              let o = (try? JSONSerialization.jsonObject(with: Data(String(text[a...b]).utf8))) as? [String: Any] else { return ([:], nil) }
        var r: [String: (String, Bool)] = [:]
        for it in (o["items"] as? [[String: Any]]) ?? [] {
            guard let id = it["id"] as? String, let s = it["summary"] as? String else { continue }
            r[id] = (s.trimmingCharacters(in: .whitespacesAndNewlines), (it["needReply"] as? Bool) ?? false)
        }
        var d: YzjDigest?
        if o["todo"] != nil || o["info"] != nil {
            let todo = ((o["todo"] as? [[String: Any]]) ?? []).compactMap { t -> YzjDigest.Todo? in
                guard let w = t["what"] as? String, !w.isEmpty else { return nil }
                return .init(who: (t["who"] as? String) ?? "", what: w, place: (t["place"] as? String) ?? "")
            }
            d = YzjDigest(todo: todo, info: ((o["info"] as? [String]) ?? []).filter { !$0.isEmpty }, rest: (o["rest"] as? String) ?? "")
        }
        return (r, d)
    }
}

// MARK: 页签用的数据和定时

@MainActor
final class YzjStore: ObservableObject {
    static let shared = YzjStore()

    @Published private(set) var convs: [YzjConv] = []
    @Published private(set) var digest: YzjDigest?
    @Published private(set) var groups: [YzjGroup] = []
    @Published private(set) var mute = YzjMute()
    @Published private(set) var updated: Date?
    @Published private(set) var issue: YzjIssue?
    @Published private(set) var refreshing = false
    /// AI 没总结成时的小提示（不算出错，卡片会显示最后一句）
    @Published private(set) var aiNote: String?
    /// 还没在页签里看过的 @我 会话数（小龙尾巴红珠子跟着加）
    @Published private(set) var newAtMe = 0

    private var cache: YzjCache
    private var timer: Timer?
    private var started = false
    private var viewing = false
    private var sleeping = false
    private var again = false
    static let interval: TimeInterval = 300
    static var dir: String { (Paths.home as NSString).appendingPathComponent("yzj") }
    static var file: String { (dir as NSString).appendingPathComponent("cache.json") }
    static var muteFile: String { (dir as NSString).appendingPathComponent("muted.json") }

    init() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        cache = (FileManager.default.contents(atPath: Self.file)).flatMap { try? dec.decode(YzjCache.self, from: $0) }
            ?? YzjCache(updated: nil, convs: [], seenAt: [], names: [:], myOpenId: nil, myName: nil)
        mute = (FileManager.default.contents(atPath: Self.muteFile)).flatMap { try? JSONDecoder().decode(YzjMute.self, from: $0) } ?? YzjMute()
        convs = cache.convs; updated = cache.updated; digest = cache.digest; groups = cache.groups ?? []
        recount()
    }

    /// 要出卡片的会话：有 @我 的排最前，再按要我回复、最后一条时间新到旧
    var sorted: [YzjConv] {
        convs.filter { !$0.isHidden }.sorted { a, b in
            if a.atMe != b.atMe { return a.atMe }
            if a.needReply != b.needReply { return a.needReply }
            return a.lastTime > b.lastTime
        }
    }
    var atMeCount: Int { convs.filter { $0.atMe && !$0.isHidden }.count }

    // MARK: 免打扰名单
    func isMuted(_ gid: String) -> Bool { mute.muted.contains(gid) }
    func isNew(_ gid: String) -> Bool { !mute.reviewed.contains(gid) }
    /// 设置列表：没标过的排前面，其余保持最近会话的顺序
    var groupsForSettings: [YzjGroup] {
        let n = groups.filter { isNew($0.id) }, o = groups.filter { !isNew($0.id) }
        return n + o
    }
    func setMuted(_ gid: String, _ on: Bool) {
        mute.muted.removeAll { $0 == gid }
        if on { mute.muted.append(gid) }
        if !mute.reviewed.contains(gid) { mute.reviewed.append(gid) }
        saveMute()
        // 这个会话下一轮要按新规则重新算
        if let i = cache.convs.firstIndex(where: { $0.groupId == gid }) { cache.convs[i].summary = nil; cache.convs[i].hidden = nil }
        refresh()
    }
    /// 「剩下的都没开免打扰」：把所有「新」标成看过
    func markAllReviewed() {
        for g in groups where !mute.reviewed.contains(g.id) { mute.reviewed.append(g.id) }
        saveMute()
    }
    private func saveMute() {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(mute) { try? d.write(to: URL(fileURLWithPath: Self.muteFile), options: .atomic) }
    }

    func start() {
        guard !started else { return }
        started = true
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleeping = true; self?.timer?.invalidate(); self?.timer = nil }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sleeping = false; self.schedule()
                // 刚醒来网络可能还没好，等半分钟再拉
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.refresh() }
            }
        }
        schedule()
        // 距离上次更新已过 5 分钟才马上拉，否则先显示缓存
        // 旧版缓存里没有顶部总结的，也马上拉一次
        if (updated.map { Date().timeIntervalSince($0) } ?? .infinity) > Self.interval - 10 || (digest == nil && !convs.isEmpty) { refresh() }
    }

    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 页签是否正在看：看着的时候把 @我 记成已看过
    func setViewing(_ v: Bool) {
        viewing = v
        if v { markSeen() }
    }

    func refresh() {
        guard !sleeping else { return }
        guard !refreshing else { again = true; return }   // 正在跑时改了免打扰：跑完再来一轮
        refreshing = true
        let prev = cache, muted = Set(mute.muted)
        Task {
            let r = await YzjEngine.round(prev: prev, muted: muted)
            self.refreshing = false
            switch r {
            case .failure(.auth): self.issue = .auth
            case .failure(.rateLimit): self.issue = .rateLimit
            case .failure(.missing): self.issue = .missing
            case .failure(.other(let m)): self.issue = .other(m)
            case .success(let round):
                self.issue = nil
                let failed = round.convs.filter { $0.aiFailed && !$0.isHidden }.count
                self.aiNote = failed > 0 ? "有 \(failed) 个会话没总结成，先显示最后一句，下轮再试"
                    : (round.aiFailed ? "这轮没生成顶部总结，先显示上一次的，下轮再试" : nil)
                self.cache.convs = round.convs
                self.cache.names = round.names
                self.cache.myOpenId = round.myOpenId; self.cache.myName = round.myName
                self.cache.digest = round.digest
                self.cache.groups = round.groups
                self.cache.updated = Date()
                // 已看过的 @我 只留还在列表里的
                let live = Set(round.convs.map(\.atKey))
                self.cache.seenAt = self.cache.seenAt.filter { live.contains($0) }
                self.convs = round.convs; self.updated = self.cache.updated; self.digest = round.digest; self.groups = round.groups
                if self.viewing { self.markSeen() } else { self.recount(); self.save() }
            }
            if self.again { self.again = false; self.refresh() }
        }
    }

    private func markSeen() {
        let ks = convs.filter { $0.atMe && !$0.isHidden }.map(\.atKey)
        let s = Set(cache.seenAt)
        if ks.contains(where: { !s.contains($0) }) { cache.seenAt += ks.filter { !s.contains($0) } }
        recount(); save()
    }
    private func recount() {
        let s = Set(cache.seenAt)
        newAtMe = convs.filter { $0.atMe && !$0.isHidden && !s.contains($0.atKey) }.count
    }
    private func save() {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(cache) { try? d.write(to: URL(fileURLWithPath: Self.file), options: .atomic) }
    }

    static func open(_ c: YzjConv) {
        guard let g = c.groupId.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let u = URL(string: "cloudhub://chat?groupId=" + g) else { return }
        NSWorkspace.shared.open(u)
    }

    // 核对截图用：直接放一组数据（不写盘）
    func setDemo(_ list: [YzjConv], digest: YzjDigest?, groups: [YzjGroup], mute: YzjMute, issue: YzjIssue?, updated: Date) {
        convs = list; self.digest = digest; self.groups = groups; self.mute = mute; self.issue = issue; self.updated = updated; recount()
    }
}
