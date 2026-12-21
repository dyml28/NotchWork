import Foundation
import SwiftUI

// MARK: - AI 待办：各 AI 工具里「等我处理」的问题
// 结构：来源（TodoSource）负责拉取和回复；AITodoStore 负责定时刷新、角标数、「已回复」状态。
// 口径：来源里状态是「需要你」的事项都显示、都计数；本地「已回复」只用来提示，不让事项消失。
// 以后接别的 AI 工具，只要再写一个 TodoSource，加进 AITodoStore.sources 即可。

struct TodoReply: Hashable {
    var label: String
    var detail: String?
    var recommended: Bool
}

struct TodoDecision: Hashable {
    var question: String
    var replies: [TodoReply]
    /// 允许多选：可以勾多个选项，勾完点「确定」
    var multi = false
}

/// 事项关联的东西：worker、链接、自动任务
struct TodoLink: Hashable {
    var label: String
    var state: String?
    /// 能点开的网址（用系统浏览器）
    var url: String?
}

/// 点开详情时才去拉的内容
struct TodoDetail {
    /// AI 抛出问题前最后一轮的完整回复；没找到就是 nil（界面退回显示问题背景）
    var conclusion: String?
    /// 读取失败的原因
    var conclusionError: String?
    /// 「在 Orca 里打开」要用的目标；拿不到就是 nil
    var openTarget: String?
    /// 事项所在的对话、所属 bot、工作区名：bot 主目录（文件夹工作区）里的对话靠它们定位
    var chat: String = ""
    var bot: String = ""
    var workspace: String = ""
    var chatTitle: String = ""
}

struct TodoItem: Identifiable, Hashable {
    /// 全局唯一：来源 + 对方的编号
    var id: String
    /// 来源名，如「Orca」
    var source: String
    /// 来源里的分组，如 bot 名
    var owner: String
    /// 事项编号（来源里的）
    var number: Int
    var title: String
    /// 这一轮问题的编号；对方换了新问题，它就变
    var eventId: String
    var gist: String
    var decisions: [TodoDecision]
    /// 回复要发到哪（来源自己解释，Orca 里是事项所在对话的编号）
    var replyTarget: String
    /// 事项所在对话的标题
    var chatTitle: String = ""
    var summary: String = ""      // 事项说明
    var doneMeans: String = ""    // 做完的标准
    var status: String = ""
    /// 事项最近一次变动的时间，也就是问题被问出来的时间
    var askedAt: Date? = nil
    var links: [TodoLink] = []
    /// 来源里查这个事项用的唯一编号
    var uid: String = ""

    var sourceLabel: String { owner.isEmpty ? source : "\(source) · \(owner)" }
}

struct TodoFetch {
    var items: [TodoItem]
    /// 部分读取失败时的提醒（有数据，但不全）
    var warning: String?
}

protocol TodoSource: Sendable {
    var name: String { get }
    /// 拉取现在所有「等我处理」的事项
    func fetch() async throws -> TodoFetch
    /// 提交一条回复：按顺序给出每个问题和所选答案，来源自己合成一条消息
    func reply(to item: TodoItem, answers: [(question: String, answer: String)]) async throws
    /// 取详情（来龙去脉、最后回复）。不实现就只显示基本字段
    func detail(for item: TodoItem) async throws -> TodoDetail?
    /// 在来源的软件里打开这件事。返回给主人看的一句提示（可能为空）
    func open(_ detail: TodoDetail) async throws -> String
}

extension TodoSource {
    func detail(for item: TodoItem) async throws -> TodoDetail? { nil }
    func open(_ detail: TodoDetail) async throws -> String { "" }
}

struct TodoError: LocalizedError {
    var message: String
    var notRunning = false
    /// 本机没装 Orca
    var notInstalled = false
    var errorDescription: String? { message }
}

// MARK: - 命令行：后台执行，单次最多 10 秒

enum CLI {
    /// 参数作为独立参数交给进程，不经过 shell
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 10) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(with: Result { try runSync(exe, args, timeout: timeout) })
            }
        }
    }

    private final class Buf: @unchecked Sendable {
        private let lock = NSLock()
        private var d = Data()
        func add(_ x: Data) { lock.lock(); d.append(x); lock.unlock() }
        var value: Data { lock.lock(); defer { lock.unlock() }; return d }
    }

    private static func runSync(_ exe: String, _ args: [String], timeout: TimeInterval) throws -> Data {
        if exe == OrcaApp.exe, !OrcaApp.installed { throw TodoError(message: OrcaApp.missing, notInstalled: true) }
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            throw exe == OrcaApp.exe ? TodoError(message: OrcaApp.missing, notInstalled: true) : TodoError(message: "没找到命令 \(exe)")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        let ob = Buf(), eb = Buf()
        out.fileHandleForReading.readabilityHandler = { h in ob.add(h.availableData) }
        err.fileHandleForReading.readabilityHandler = { h in eb.add(h.availableData) }
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { throw TodoError(message: "命令启动失败：\(error.localizedDescription)") }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            p.terminate()
            throw TodoError(message: "命令超过 \(Int(timeout)) 秒没有响应")
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        ob.add((try? out.fileHandleForReading.readToEnd()) ?? Data())
        eb.add((try? err.fileHandleForReading.readToEnd()) ?? Data())
        let o = ob.value
        // 成功和失败都尽量解析 JSON 里的原因
        if let msg = jsonError(o) { throw classify(msg) }
        if p.terminationStatus != 0 {
            let e = String(decoding: eb.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let first = e.split(separator: "\n").first.map(String.init) ?? "退出码 \(p.terminationStatus)"
            throw classify(first)
        }
        return o
    }

    private static func jsonError(_ d: Data) -> String? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (j["ok"] as? Bool) == false else { return nil }
        return ((j["error"] as? [String: Any])?["message"] as? String) ?? "命令返回失败"
    }

    private static func classify(_ msg: String) -> TodoError {
        let l = msg.lowercased()
        let down = ["not running", "econnrefused", "no running", "isn't running", "is not running", "cannot connect", "could not connect", "enoent", "runtime unavailable", "not reachable"]
        if down.contains(where: { l.contains($0) }) { return TodoError(message: "Orca 未运行", notRunning: true) }
        return TodoError(message: msg)
    }

    /// 取 {"ok":true,"result":...} 里的 result
    static func result(_ d: Data) throws -> [String: Any] {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], (j["ok"] as? Bool) == true,
              let r = j["result"] as? [String: Any] else { throw TodoError(message: "读不懂命令的输出") }
        return r
    }
}

// MARK: - Orca 装在哪：用 Orca.app 里自带的 orca 命令（不另外装）

enum OrcaApp {
    static var app: String { AIRuntime.appsRoot + "/Orca.app" }
    static var exe: String { app + "/Contents/Resources/bin/orca" }
    /// 本机装没装（不看开关）
    static var detected: Bool { FileManager.default.isExecutableFile(atPath: exe) }
    /// 能用：装了、设置里也开着（关掉时按没装处理）
    static var installed: Bool { detected && ToolSwitch.allowed("orca") }
    static var version: String? { NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String }
    static let site = "https://onorca.dev"
    static var missing: String { detected ? ToolSwitch.offMsg("Orca") : "本机没装 Orca（没找到 Orca.app 里的 orca 命令）：到 \(site) 下载安装" }
}

// MARK: - 来源：Orca

struct OrcaSource: TodoSource {
    let name = "Orca"
    static var exe: String { OrcaApp.exe }

    func fetch() async throws -> TodoFetch {
        let bots = try CLI.result(try await CLI.run(Self.exe, ["bot", "list", "--json"]))["bots"] as? [[String: Any]] ?? []
        let names = bots.compactMap { $0["name"] as? String }
        var items: [TodoItem] = []
        var failed: [String] = []
        var firstErr: TodoError?
        await withTaskGroup(of: (String, Result<[TodoItem], Error>).self) { g in
            for n in names {
                g.addTask {
                    do {
                        let d = try await CLI.run(Self.exe, ["bot", "item", "list", "--bot", n, "--status", "needs_you", "--limit", "100", "--json"])
                        return (n, .success(Self.parse(try CLI.result(d), bot: n)))
                    } catch { return (n, .failure(error)) }
                }
            }
            for await (n, r) in g {
                switch r {
                case .success(let l): items += l
                case .failure(let e): failed.append(n); if firstErr == nil { firstErr = (e as? TodoError) ?? TodoError(message: e.localizedDescription) }
                }
            }
        }
        if !names.isEmpty, failed.count == names.count, let e = firstErr { throw e }
        let warn = failed.isEmpty ? nil : "有 \(failed.count) 个 bot 读取失败：" + failed.joined(separator: "、")
        return TodoFetch(items: items, warning: warn)
    }

    /// 取状态是 needs_you 的所有事项（和 Orca「需要你」一一对应）。没带问题的也要，退回用标题当一个问题
    static func parse(_ r: [String: Any], bot: String) -> [TodoItem] {
        let arr = r["items"] as? [[String: Any]] ?? []
        return arr.compactMap { it in
            guard (it["status"] as? String) == "needs_you", let number = it["number"] as? Int else { return nil }
            let q = it["question"] as? [String: Any] ?? [:]
            let eid = (q["eventId"] as? String) ?? "noq"
            let decisions: [TodoDecision] = (q["decisions"] as? [[String: Any]] ?? []).map { d in
                TodoDecision(question: d["question"] as? String ?? "",
                             replies: (d["replies"] as? [[String: Any]] ?? []).map {
                                 TodoReply(label: $0["label"] as? String ?? "", detail: $0["detail"] as? String, recommended: ($0["recommended"] as? Bool) ?? false)
                             },
                             multi: ["multiSelect", "multiple", "allowMultiple", "multi"].contains { (d[$0] as? Bool) == true })
            }
            let owner = ((it["owner"] as? [String: Any])?["name"] as? String) ?? bot
            let chat = ((it["chat"] as? [String: Any])?["id"] as? String) ?? ""
            let title = it["title"] as? String ?? "事项 \(number)"
            // 没有结构化问题时，退回用整段说明当一个问题
            var ds = decisions
            if ds.isEmpty { ds = [TodoDecision(question: (q["text"] as? String) ?? title, replies: [])] }
            var t = TodoItem(id: "orca:\(owner):\(number)", source: "Orca", owner: owner, number: number, title: title,
                             eventId: eid, gist: (q["gist"] as? String) ?? "", decisions: ds, replyTarget: chat)
            t.chatTitle = ((it["chat"] as? [String: Any])?["title"] as? String) ?? ""
            t.summary = (it["description"] as? String) ?? ""
            t.doneMeans = (it["doneMeans"] as? String) ?? ""
            t.status = (it["status"] as? String) ?? ""
            t.uid = (it["uid"] as? String) ?? ""
            if let ms = (it["updatedAt"] as? NSNumber)?.doubleValue { t.askedAt = Date(timeIntervalSince1970: ms / 1000) }
            t.links = (it["links"] as? [[String: Any]] ?? []).map(Self.parseLink)
            return t
        }
    }

    static func parseLink(_ l: [String: Any]) -> TodoLink {
        let kind = l["kind"] as? String ?? ""
        let ref = l["ref"] as? String ?? ""
        let pr = l["pr"] as? [String: Any]
        let prUrl = (pr?["url"] as? String) ?? (l["url"] as? String)
        switch kind {
        case "dispatch":
            let st = (l["state"] as? String).map(Self.linkState)
            return TodoLink(label: "worker：" + ((l["title"] as? String) ?? ref), state: st, url: prUrl)
        case "url":
            return TodoLink(label: ref, state: nil, url: ref.hasPrefix("http") ? ref : nil)
        case "automation":
            return TodoLink(label: "自动任务" + ((l["name"] as? String).map { "：" + $0 } ?? ""), state: (l["active"] as? Bool).map { $0 ? "运行中" : "已停用" }, url: nil)
        default:
            return TodoLink(label: (kind.isEmpty ? "" : kind + "：") + ref, state: nil, url: prUrl ?? (ref.hasPrefix("http") ? ref : nil))
        }
    }
    static func linkState(_ s: String) -> String {
        ["working": "进行中", "done": "已完成", "settled": "已完成", "failed": "失败", "blocked": "被卡住", "waiting": "等待中", "stopped": "已停止"][s] ?? s
    }
    static func statusName(_ s: String) -> String {
        ["planned": "计划中", "in_progress": "进行中", "needs_you": "等你处理", "waiting": "等待中", "done": "已完成", "canceled": "已取消", "cancelled": "已取消"][s] ?? s
    }

    /// 从后往前找第一条 AI 的正式回复：跳过 NO_REPLY 和太短的（20 字以内）
    static func lastConclusion(_ r: [String: Any]) -> String? {
        let entries = r["entries"] as? [[String: Any]] ?? []
        for e in entries.reversed() {
            guard (e["kind"] as? String) == "message", (e["role"] as? String) == "assistant",
                  let t = e["text"] as? String else { continue }
            let x = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if x == "NO_REPLY" || x.count <= 20 { continue }
            return x
        }
        return nil
    }

    func detail(for item: TodoItem) async throws -> TodoDetail? {
        var d = TodoDetail()
        d.chat = item.replyTarget; d.bot = item.owner; d.chatTitle = item.chatTitle
        guard !item.replyTarget.isEmpty else { return d }
        let chat = item.replyTarget
        async let rd: Result<Data, Error> = { do { return .success(try await CLI.run(Self.exe, ["agent", "read", chat, "--limit", "40", "--json"])) } catch { return .failure(error) } }()
        async let sh: Data? = try? await CLI.run(Self.exe, ["agent", "show", chat, "--json"])
        let (readRes, showData) = await (rd, sh)
        switch readRes {
        case .success(let data):
            if let r = try? CLI.result(data) { d.conclusion = Self.lastConclusion(r) }
            else { d.conclusionError = "读不懂对话内容" }
        case .failure(let e): d.conclusionError = (e as? TodoError)?.message ?? e.localizedDescription
        }
        if let showData, let r = try? CLI.result(showData), let p = (r["places"] as? [[String: Any]])?.first,
           let w = p["worktreeId"] as? String, !w.isEmpty {
            d.openTarget = w
            d.workspace = (p["workspace"] as? String) ?? ""
        }
        return d
    }

    func open(_ detail: TodoDetail) async throws -> String {
        guard let w = detail.openTarget else { throw TodoError(message: "没有可打开的位置") }
        if !w.hasPrefix("folder:") {
            _ = try CLI.result(try await CLI.run(Self.exe, ["worktree", "activate", "--worktree", w, "--json"]))
            return ""
        }
        return await Self.openBotChat(chat: detail.chat, bot: detail.bot, workspace: detail.workspace, title: detail.chatTitle)
    }

    /// bot 主目录是文件夹工作区，Orca 命令行不能 activate 它：改用「打开 bot 的某个对话」并设为当前标签，再把 Orca 叫到前面。
    /// 定位不到对话时只把 Orca 叫到前面，返回一句告诉主人去哪找；不把命令行的英文报错原样给主人
    static func openBotChat(chat: String, bot: String, workspace: String, title: String) async -> String {
        var opened = false
        if !chat.isEmpty, !bot.isEmpty {
            let id = chat.hasPrefix("chat:") ? chat : "chat:" + chat
            opened = (try? CLI.result(try await CLI.run(exe, ["bot", "chats", "open", id, "--bot", bot, "--focus", "--json"]))) != nil
        }
        await MainActor.run {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: OrcaApp.app), configuration: .init())
        }
        if opened { return "" }
        let place = workspace.isEmpty ? bot : workspace
        let t = title.isEmpty ? "" : "里的「\(OrcaLookup.short(title, 16))」"
        return place.isEmpty ? "已打开 Orca，请在左侧找到这个事项所在的对话" : "已打开 Orca，请在左侧找到「\(place)」\(t)"
    }

    /// 合成发给事项所在对话的那一句。一个问题：沿用原来的写法；多个问题：开头相同，后面按问题顺序逐条写「问题原文：所选答案」
    static func composeReply(_ item: TodoItem, _ answers: [(question: String, answer: String)]) -> String {
        let head = "回复事项「\(item.title)」（item:\(item.number)）"
        if answers.count == 1 { return head + "的问题「\(answers[0].question)」：\(answers[0].answer)" }
        let lines = answers.enumerated().map { "\($0.offset + 1). \($0.element.question)：\($0.element.answer)" }
        return head + "的 \(answers.count) 个问题，答案如下：\n" + lines.joined(separator: "\n")
    }

    func reply(to item: TodoItem, answers: [(question: String, answer: String)]) async throws {
        let text = Self.composeReply(item, answers)
        // 调试用：演示事项不发消息。NOTCH_TODO_DRYRUN=文件 时把合成的话写进去；NOTCH_TODO_FAIL 指向的文件存在时模拟发送失败
        if item.uid == "demo" {
            let env = ProcessInfo.processInfo.environment
            if let f = env["NOTCH_TODO_FAIL"], FileManager.default.fileExists(atPath: f) { throw TodoError(message: "模拟发送失败") }
            if let f = env["NOTCH_TODO_DRYRUN"] {
                let old = (try? String(contentsOfFile: f, encoding: .utf8)) ?? ""
                try? (old + text + "\n=====\n").write(toFile: f, atomically: true, encoding: .utf8)
            }
            return
        }
        guard !item.replyTarget.isEmpty else { throw TodoError(message: "这条事项没有对应的对话，没法回复") }
        _ = try CLI.result(try await CLI.run(Self.exe, ["agent", "send", item.replyTarget, text, "--json"]))
    }
}

// MARK: - 状态、刷新、已回复

@MainActor
final class AITodoStore: ObservableObject {
    static let shared = AITodoStore()
    let sources: [TodoSource] = [OrcaSource()]

    @Published private(set) var items: [TodoItem] = []
    /// 来源名 → 出错原因（没出错就没有）
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var warnings: [String: String] = [:]
    @Published private(set) var loaded = false
    @Published private(set) var refreshing = false
    /// 已回复的问题：key → 当时回复的话。key 里含 eventId，对方换了新问题就不再匹配。
    /// 只是本地记录，用来在卡片上提示「你已回复」；事项是否显示、怎么计数只看 Orca 状态
    @Published private(set) var replied: [String: String] = [:]
    /// 点了「再回复」、正在重新作答的事项（sendKey）。不存本地，重开桌宠就回到「你已回复」
    @Published private(set) var again: Set<String> = []
    @Published private(set) var sending: Set<String> = []
    @Published private(set) var sendErrors: [String: String] = [:]
    /// 多问题事项里已选但还没发出的答案：key（含 eventId）→ 所选的文字（多选可以有多个）。存在本地，换了新一轮问题就作废
    @Published private(set) var drafts: [String: [String]] = [:]
    /// 多选问题里点过「确定」的 key
    @Published private(set) var confirmed: Set<String> = []
    /// 详情：事项编号 → 正在加载（nil 值不存）/ 已加载
    @Published private(set) var details: [String: TodoDetail] = [:]
    @Published private(set) var detailLoading: Set<String> = []
    @Published private(set) var openError: String?
    /// 打开成功但没能直接定位时，告诉主人去哪找的一句话
    @Published private(set) var openNote: String?

    private static let defaultsKey = "aiTodoReplied"
    private var panelOpen = false
    private var timer: Timer?
    private var started = false

    private static let draftsKey = "aiTodoDrafts"
    private static let confirmedKey = "aiTodoConfirmed"

    init() {
        replied = (UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
        drafts = (UserDefaults.standard.dictionary(forKey: Self.draftsKey) as? [String: [String]]) ?? [:]
        confirmed = Set(UserDefaults.standard.stringArray(forKey: Self.confirmedKey) ?? [])
    }
    private func saveDrafts() {
        UserDefaults.standard.set(drafts, forKey: Self.draftsKey)
        UserDefaults.standard.set(Array(confirmed), forKey: Self.confirmedKey)
    }

    static func key(_ it: TodoItem, _ idx: Int) -> String { "\(it.id)#\(it.eventId)#\(idx)" }
    func isReplied(_ it: TodoItem, _ idx: Int) -> Bool { replied[Self.key(it, idx)] != nil }
    func unreplied(_ it: TodoItem) -> Int { it.decisions.indices.filter { !isReplied(it, $0) }.count }
    /// 这一轮问题都回过了（本地记录），但对方还没改状态，事项仍是「需要你」
    func repliedAll(_ it: TodoItem) -> Bool { !it.decisions.isEmpty && unreplied(it) == 0 }
    func isAgain(_ it: TodoItem) -> Bool { again.contains(Self.sendKey(it)) }
    /// 小龙和页签上的角标数：「需要你」的事项条数，和 Orca 对得上。回没回复过都算，一个事项多个问题也只算 1。来源出错时不计
    var badge: Int { items.count }
    var pendingCount: Int { badge - repliedCount }
    /// 旧口径：本地还没回复的问题总数（notchctl 的 unanswered 字段沿用）
    var unansweredQuestions: Int { items.reduce(0) { $0 + unreplied($1) } }
    /// 你已回复、对方还没处理的事项条数
    var repliedCount: Int { items.filter { repliedAll($0) }.count }
    var hasError: Bool { !errors.isEmpty }

    /// 未处理的排前面，再按事项编号新到旧
    var sortedItems: [TodoItem] {
        items.sorted { a, b in
            let ua = unreplied(a) > 0, ub = unreplied(b) > 0
            if ua != ub { return ua }
            return a.number > b.number
        }
    }

    // MARK: 定时刷新：面板打开 15 秒，关着 60 秒
    func start() {
        guard !started else { return }
        started = true
        refresh()
        schedule()
    }
    func setPanelOpen(_ open: Bool) {
        guard open != panelOpen else { return }
        panelOpen = open
        schedule()
        if open { refresh() }
    }
    private func schedule() {
        timer?.invalidate()
        let t = Timer(timeInterval: panelOpen ? 15 : 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let srcs = sources
        Task {
            var all: [TodoItem] = []
            var errs: [String: String] = [:]
            var warns: [String: String] = [:]
            for s in srcs {
                do {
                    let f = try await s.fetch()
                    all += f.items
                    if let w = f.warning { warns[s.name] = w }
                } catch {
                    errs[s.name] = (error as? TodoError)?.message ?? error.localizedDescription
                }
            }
            self.apply(all, errs, warns, fetched: Set(srcs.map { $0.name }.filter { errs[$0] == nil }))
        }
    }

    private func apply(_ all: [TodoItem], _ errs: [String: String], _ warns: [String: String], fetched: Set<String>) {
        // 值没变的不重新赋：每次赋值都会让盯着它的界面（页签角标、列表、小龙）重画一遍
        refreshing = false
        if !loaded { loaded = true }
        if errors != errs { errors = errs }
        if warnings != warns { warnings = warns }
        // 出错的来源：数据当作没有，角标不显示
        if items != all { items = all }
        // 调试用：NOTCH_FAKE_TODO=1 时塞一条假事项，方便截图核对角标和展开样子（不会发出任何消息）
        if ProcessInfo.processInfo.environment["NOTCH_FAKE_TODO"] == "1" {
            items.append(TodoItem(id: "orca:演示:1", source: "Orca", owner: "研发助手", number: 1, title: "合并前要不要补回归测试",
                eventId: "demo1", gist: "改动涉及空间同步，目前只有手测。补自动化测试大约多花半天。",
                decisions: [TodoDecision(question: "要补回归测试吗？", replies: [TodoReply(label: "先补", detail: "多花半天，更稳", recommended: true), TodoReply(label: "先合并", detail: nil, recommended: false)]),
                            TodoDecision(question: "要覆盖哪些场景？（可多选）", replies: [TodoReply(label: "已有空间覆盖", detail: nil, recommended: true), TodoReply(label: "异常回滚", detail: nil, recommended: false), TodoReply(label: "并发保存", detail: nil, recommended: false)], multi: true)], replyTarget: "",
                chatTitle: "空间同步覆盖风险排查", summary: "把空间同步改成保存后立即同步，并补齐异常处理。", doneMeans: "手测通过；MR 合并；交互稿同步", status: "needs_you",
                askedAt: Date().addingTimeInterval(-25 * 60),
                links: [TodoLink(label: "worker：空间同步改造", state: "进行中", url: nil), TodoLink(label: "https://example.com/demo/project-a/merge_requests/1", state: nil, url: "https://example.com/demo/project-a/merge_requests/1")],
                uid: "demo"))
        }
        // 清掉已经不存在（问题消失或换了新问题）的已回复记录；只清读取成功的来源
        let live = Set(all.flatMap { it in it.decisions.indices.map { Self.key(it, $0) } })
        let stale = replied.keys.filter { k in
            let src = k.split(separator: ":", maxSplits: 1).first.map { String($0).capitalized } ?? ""
            return fetched.contains(where: { $0.lowercased() == src.lowercased() }) && !live.contains(k)
        }
        if !stale.isEmpty {
            stale.forEach { replied.removeValue(forKey: $0) }
            UserDefaults.standard.set(replied, forKey: Self.defaultsKey)
        }
        let liveSend = Set(items.map { Self.sendKey($0) })
        let keptAgain = again.filter { liveSend.contains($0) }
        if keptAgain != again { again = keptAgain }
        // 已选未发的答案：事项关闭、问题被新一轮替换（key 对不上）就清掉。该来源有 bot 读取失败时不清，免得误删
        let staleDrafts = Set(drafts.keys).union(confirmed).filter { k in
            let src = k.split(separator: ":", maxSplits: 1).first.map { String($0) } ?? ""
            return fetched.contains(where: { $0.lowercased() == src.lowercased() && warns[$0] == nil }) && !live.contains(k)
        }
        if !staleDrafts.isEmpty {
            staleDrafts.forEach { drafts.removeValue(forKey: $0); confirmed.remove($0) }
            saveDrafts()
        }
    }

    // MARK: 详情：打开弹窗时才去拉
    func loadDetail(_ it: TodoItem) {
        if it.uid == "demo" {
            details[it.id] = TodoDetail(conclusion: """
            ## 空间同步改完了，卡在回归测试

            我把「保存后立即同步」改好了，手测通过。**但有一处我拿不准：**

            - 改动碰到了空间同步的**覆盖逻辑**：已有空间时，新同步会覆盖手动加的部分
            - 目前只有手测，没有自动化覆盖这条路径
            - 补自动化测试大约要多花半天

            相关代码在 `space_sync.go` 的保存流程里：

            ```go
            func SaveWorkspace(ws *Workspace) error {
                if err := syncSpace(ws); err != nil { return err }
                return store.Save(ws)
            }
            ```

            如果现在合并，风险是覆盖逻辑出问题时没人能第一时间发现。我倾向先补测试，你定。
            """,
                                           openTarget: "demo")
            return
        }
        guard !detailLoading.contains(it.id), let src = sources.first(where: { $0.name == it.source }) else { return }
        detailLoading.insert(it.id); openError = nil; openNote = nil
        Task {
            self.details[it.id] = (try? await src.detail(for: it)) ?? TodoDetail()
            self.detailLoading.remove(it.id)
        }
    }
    func openInSource(_ it: TodoItem) {
        guard let d = details[it.id], let src = sources.first(where: { $0.name == it.source }) else { return }
        openError = nil; openNote = nil
        Task {
            do { let h = try await src.open(d); self.openNote = h.isEmpty ? nil : h }
            catch { self.openError = "打开失败：" + ((error as? TodoError)?.message ?? error.localizedDescription) }
        }
    }
    func item(_ id: String) -> TodoItem? { items.first { $0.id == id } }

    // MARK: 回复：一个事项的问题全部选完，才合成一条发出
    static func sendKey(_ it: TodoItem) -> String { "\(it.id)#\(it.eventId)" }
    /// 还没发出的问题（按顺序）。「再回复」时所有问题都重新答
    func pendingIdx(_ it: TodoItem) -> [Int] { isAgain(it) ? Array(it.decisions.indices) : it.decisions.indices.filter { !isReplied(it, $0) } }
    func canAnswer(_ it: TodoItem, _ idx: Int) -> Bool { idx < it.decisions.count && pendingIdx(it).contains(idx) }

    /// 「再回复」：回过的事项重新作答，发出后覆盖本地的已回复记录
    func startAgain(_ it: TodoItem) {
        guard repliedAll(it), !isSending(it) else { return }
        again.insert(Self.sendKey(it))
    }
    /// 取消再回复：丢掉这次选了但没发的答案，回到「你已回复」
    func cancelAgain(_ it: TodoItem) {
        guard isAgain(it), !isSending(it) else { return }
        again.remove(Self.sendKey(it))
        for i in it.decisions.indices { let k = Self.key(it, i); drafts.removeValue(forKey: k); confirmed.remove(k) }
        sendErrors[Self.sendKey(it)] = nil
        saveDrafts()
    }
    func isAnswered(_ it: TodoItem, _ idx: Int) -> Bool {
        let k = Self.key(it, idx)
        guard let d = drafts[k], !d.isEmpty else { return false }
        return it.decisions[idx].multi ? confirmed.contains(k) : true
    }
    func selection(_ it: TodoItem, _ idx: Int) -> [String] { drafts[Self.key(it, idx)] ?? [] }
    /// 「已选 x/y」：x 是已选完的问题数，y 是还没发出的问题总数
    func progress(_ it: TodoItem) -> (done: Int, total: Int) {
        let p = pendingIdx(it)
        return (p.filter { isAnswered(it, $0) }.count, p.count)
    }
    func isSending(_ it: TodoItem) -> Bool { sending.contains(Self.sendKey(it)) }

    /// 点选项。单选：选中它（改选就换掉）；多选：勾上或取消勾选，要点「确定」才算这一题选完
    func choose(_ it: TodoItem, _ idx: Int, label: String) {
        guard canAnswer(it, idx), !isSending(it) else { return }
        let k = Self.key(it, idx)
        if it.decisions[idx].multi {
            var cur = drafts[k] ?? []
            if let i = cur.firstIndex(of: label) { cur.remove(at: i) } else { cur.append(label) }
            drafts[k] = cur.isEmpty ? nil : cur
            confirmed.remove(k)
        } else {
            drafts[k] = [label]
        }
        saveDrafts()
        trySend(it)
    }
    /// 「其他（自己写）」：单选时替换所选；多选时加进已勾的，并算这一题选完
    func chooseOther(_ it: TodoItem, _ idx: Int, text: String) {
        let a = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, canAnswer(it, idx), !isSending(it) else { return }
        let k = Self.key(it, idx)
        if it.decisions[idx].multi {
            var cur = drafts[k] ?? []
            if !cur.contains(a) { cur.append(a) }
            drafts[k] = cur
            confirmed.insert(k)
        } else {
            drafts[k] = [a]
        }
        saveDrafts()
        trySend(it)
    }
    func confirmMulti(_ it: TodoItem, _ idx: Int) {
        let k = Self.key(it, idx)
        guard canAnswer(it, idx), !(drafts[k] ?? []).isEmpty, !isSending(it) else { return }
        confirmed.insert(k)
        saveDrafts()
        trySend(it)
    }

    /// 还没发出的问题都选完了，就合成一条发出；没选完什么也不做。发送失败时已选的保留，可以重试
    func trySend(_ it: TodoItem) {
        let pend = pendingIdx(it)
        let sk = Self.sendKey(it)
        guard !pend.isEmpty, pend.allSatisfy({ isAnswered(it, $0) }), !sending.contains(sk),
              let src = sources.first(where: { $0.name == it.source }) else { return }
        let picked = pend.map { (idx: $0, answer: (drafts[Self.key(it, $0)] ?? []).joined(separator: "、")) }
        let qa = picked.map { (question: it.decisions[$0.idx].question, answer: $0.answer) }
        sending.insert(sk); sendErrors[sk] = nil
        Task {
            do {
                try await src.reply(to: it, answers: qa)
                for p in picked {
                    let k = Self.key(it, p.idx)
                    self.replied[k] = p.answer
                    self.drafts.removeValue(forKey: k); self.confirmed.remove(k)
                }
                self.again.remove(sk)
                UserDefaults.standard.set(self.replied, forKey: Self.defaultsKey)
                self.saveDrafts()
            } catch {
                self.sendErrors[sk] = "发送失败：" + ((error as? TodoError)?.message ?? error.localizedDescription) + "。已选的答案还在，点「重试」再发一次"
            }
            self.sending.remove(sk)
        }
    }
}
