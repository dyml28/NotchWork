import AppKit
import CryptoKit
import Foundation

// 挂了多久、待测列表、每晚 23:00 整合小结。
// 整合的原则：先不用 AI 判断有没有变化；有变化才把「增量」交给只读的默认 AI（设置里选，默认本机第一个装了的），让它输出 JSON；
// 所有改动（收起旧对话、改写待测试清单）都由应用自己执行，改之前先备份，之后都能撤销。

// MARK: - 挂了多久

enum Age {
    /// 超过 1 天黄色，超过 3 天红色
    static func level(_ m: Double) -> Int { m > 4320 ? 2 : (m > 1440 ? 1 : 0) }
    /// dayOnly：清单里的待测行只有日期、没有钟点，只按整天算
    static func label(_ m: Double, dayOnly: Bool = false) -> String {
        if dayOnly {
            let d = Int((m / 1440).rounded())
            return d <= 0 ? "今天" : "已挂 \(d) 天"
        }
        if m >= 1440 { return "已挂 \(Int(m / 1440)) 天" }
        if m >= 60 { return "已挂 \(Int(m / 60)) 小时" }
        return "已挂不到 1 小时"
    }
}

let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()

// MARK: - 待测试清单文件

enum Checklist {
    static var path: String {
        ProcessInfo.processInfo.environment["NOTCH_CHECKLIST"]
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("Documents/待测试清单.md")
    }
    static func read() -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    static func split(_ text: String) -> [String] { text.components(separatedBy: "\n") }

    /// 「## 待测试」到下一个「## 」之间的行号范围
    static func pendingRange(_ lines: [String]) -> Range<Int>? {
        guard let s = lines.firstIndex(where: { $0.hasPrefix("## 待测试") }) else { return nil }
        let e = lines[(s + 1)...].firstIndex(where: { $0.hasPrefix("## ") }) ?? lines.count
        return (s + 1)..<e
    }
    static let openMark = "- [ ] "
    static func pendingLines(_ text: String) -> [String] {
        let l = split(text)
        guard let r = pendingRange(l) else { return [] }
        return l[r].filter { $0.hasPrefix(openMark) }
    }
    /// 「- [ ] 2026-12-10 说明」拆成日期和说明
    static func parse(_ line: String) -> (date: String?, body: String) {
        var b = line.hasPrefix(openMark) ? String(line.dropFirst(openMark.count)) : line
        if b.count >= 10, let r = b.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
            let d = String(b[r]); b = String(b[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (d, b)
        }
        return (nil, b)
    }
    static func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
    /// 「待测试」段落的内容哈希：段落里任何一行变了都会不一样
    static func sectionHash(_ text: String?) -> String {
        guard let text else { return "" }
        let l = split(text)
        guard let r = pendingRange(l) else { return "" }
        return sha(l[r].joined(separator: "\n"))
    }
    static func atomicWrite(_ text: String) -> Bool {
        let tmp = path + ".nwtmp"
        guard FileManager.default.createFile(atPath: tmp, contents: Data(text.utf8)) else { return false }
        if (try? FileManager.default.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: tmp))) == nil {
            try? FileManager.default.removeItem(atPath: tmp); return false
        }
        return true
    }
}

// MARK: - 待测列表（实时，不用 AI）

struct PendingItem: Identifiable, Hashable {
    var id: String
    var text: String
    var minutes: Double
    var dayOnly: Bool
    /// 来自对话（阶段是待测试）时的对话编号
    var convId: String?
    /// 来自清单时的原文行（勾掉时按原文找位置）
    var raw: String? = nil
}

@MainActor
final class PendingStore: ObservableObject {
    static let shared = PendingStore()
    @Published private(set) var items: [PendingItem] = []
    private var lastKey = ""

    /// 对话里的需求编号（如 US-2026-012182、NW-9），清单行里带同一个编号就不重复列
    static func code(_ item: String?) -> String? {
        guard let t = item?.split(separator: " ").first.map(String.init), t.contains(where: \.isNumber) else { return nil }
        return t
    }

    func reload(now: Date = Date()) {
        let text = Checklist.read() ?? ""
        let lines = Checklist.pendingLines(text)
        var out: [PendingItem] = []
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        for (i, l) in lines.enumerated() {
            let p = Checklist.parse(l)
            var m = 0.0
            if let d = p.date, let dd = dayFmt.date(from: d) {
                m = max(0, Double(cal.dateComponents([.day], from: cal.startOfDay(for: dd), to: today).day ?? 0)) * 1440
            }
            out.append(PendingItem(id: "L\(i)-" + Checklist.sha(l).prefix(8), text: p.body, minutes: m, dayOnly: true, convId: nil, raw: l))
        }
        for c in Store.shared.open where c.stageValue == .test {
            if let code = Self.code(c.item), lines.contains(where: { $0.contains(code) }) { continue }
            let since = parseDate(c.stageAt) ?? parseDate(c.createdAt)
            let m = since.map { max(0, now.timeIntervalSince($0) / 60) } ?? 0
            out.append(PendingItem(id: "C-" + c.id, text: (c.testWhat?.isEmpty == false ? c.testWhat! : c.title), minutes: m, dayOnly: false, convId: c.id))
        }
        out.sort { $0.minutes > $1.minutes }
        let key = out.map { $0.id + "\(Int($0.minutes / 60))" }.joined(separator: ",")
        if key != lastKey { lastKey = key; items = out }
    }

    /// 挂了超过 3 天的待测项数量
    var overdue: Int { items.filter { $0.minutes > 4320 }.count }
}

// MARK: - 整合小结的数据

struct DigestLine: Codable, Hashable {
    var key: String
    var title: String
    var status: String
    var convs: [String]
}
struct DigestSnapshot: Codable {
    var convs: [String: String] = [:]
    var checklist: String = ""
    var lines: [String] = []
    /// 记忆：编号 → 内容指纹（旧快照里没有）
    var mem: [String: String]? = nil
}
struct DigestState: Codable {
    var lastSlot: String?
    var snapshot: DigestSnapshot?
    var lines: [DigestLine] = []
    /// 用户撤销过收起的对话：以后不再自动收起
    var keepOpen: [String] = []
    var lastRecord: String?
    var lastNote: String?
    /// 上次整合记忆的时间（秒）和那时各条记忆的指纹：满 7 天才再整合一次，只看这之后有变化的分组
    var memAt: Double? = nil
    var memSig: [String: String]? = nil
}
struct DigestCollapse: Codable, Hashable {
    var conv: String, by: String, title: String, byTitle: String, reason: String
    var undone: Bool = false
    /// done = A 已在 B 里完成；continued = A 已被 B 接着推进（旧小结里没有这个字段，按 done 显示）
    var how: String? = nil
}
struct DigestMerge: Codable, Hashable {
    var newLine: String
    var oldLines: [String]
    var note: String
    var undone: Bool = false
}
/// 每晚整合里合并的记忆：几条合成一条（撤销靠记忆自己的改动记录）
struct DigestMemMerge: Codable, Hashable {
    var log: String
    var group: String
    var text: String
    var olds: [String]
    var reason: String = ""
    var undone: Bool = false
}
struct DigestRemove: Codable, Hashable {
    var line: String, reason: String
    var undone: Bool = false
}
struct DigestRecord: Codable {
    var file: String = ""
    var date: String = ""
    var ranAt: String = ""
    var summary: String = ""
    var lines: [DigestLine] = []
    var collapsed: [DigestCollapse] = []
    var merged: [DigestMerge] = []
    var removed: [DigestRemove] = []
    /// 没能在清单里对上原文、所以没动的行
    var unmatched: [String] = []
    var backup: String?
    var fileHashAfter: String?
    var checklistUndone: Bool = false
    var testWhatBefore: [String: String] = [:]
    /// 记忆的合并（旧小结里没有）
    var memMerged: [DigestMemMerge]? = nil
    var changed: Bool { !collapsed.isEmpty || !merged.isEmpty || !removed.isEmpty || !(memMerged ?? []).isEmpty }
}

// MARK: - AI 返回的格式

struct AIPlan: Codable {
    struct Line: Codable { var key: String?; var title: String?; var status: String?; var convs: [String]? }
    struct Collapse: Codable { var conv: String?; var by: String?; var reason: String? }
    struct Test: Codable { var replaces: [String]?; var line: String?; var testWhat: String?; var convs: [String]? }
    struct Remove: Codable { var line: String?; var reason: String? }
    struct Mem: Codable { var replaces: [String]?; var group: String?; var text: String?; var scene: String?; var reason: String? }
    var lines: [Line]?
    var memory: [Mem]?
    var collapse: [Collapse]?
    var tests: [Test]?
    var remove: [Remove]?
    var summary: String?
}

enum DigestParse {
    /// 从 AI 的回答里取出 JSON：容忍前后有说明文字、有 ``` 围栏
    static func plan(_ text: String) -> Result<AIPlan, AIError> {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return .failure(AIError(msg: "回答里没有 JSON")) }
        let s = String(text[a...b])
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else { return .failure(AIError(msg: "JSON 解析失败")) }
        guard !Set(obj.keys).isDisjoint(with: ["lines", "collapse", "tests", "remove", "summary", "memory"]) else { return .failure(AIError(msg: "JSON 里没有约定的字段")) }
        guard let p = try? JSONDecoder().decode(AIPlan.self, from: Data(s.utf8)) else { return .failure(AIError(msg: "JSON 字段类型不对")) }
        return .success(p)
    }
}

// MARK: - 整合引擎

typealias DigestAI = @MainActor (String) async -> Result<String, AIError>

enum DigestResult {
    case skipped(String)
    case done(DigestRecord)
    case failed(String)
}

struct PromptCtx {
    var prompt: String
    var conv: [String: String] = [:]   // C1 -> 真实对话编号
    var line: [String: String] = [:]   // L1 -> 清单里的原文行
    var mem: [String: String] = [:]    // M1 -> 记忆编号
}

@MainActor
final class DigestEngine: ObservableObject {
    static let shared = DigestEngine()
    @Published private(set) var latest: DigestRecord?
    @Published private(set) var running = false
    @Published private(set) var note = ""
    @Published private(set) var state = DigestState()
    var verbose = false

    static var dir: String { (Paths.home as NSString).appendingPathComponent("digest") }
    static var backupDir: String { (dir as NSString).appendingPathComponent("backup") }
    private var stateFile: String { (Self.dir as NSString).appendingPathComponent("state.json") }
    private var logFile: String { (Self.dir as NSString).appendingPathComponent("log.txt") }
    private var timer: Timer?

    init() { loadState() }

    // MARK: 存取
    func loadState() {
        if let d = FileManager.default.contents(atPath: stateFile), let s = try? JSONDecoder().decode(DigestState.self, from: d) { state = s }
        else { state = DigestState() }
        note = state.lastNote ?? ""
        if let f = state.lastRecord { latest = loadRecord(f) } else { latest = nil }
    }
    private func saveState() {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let b = try? enc.encode(state) { FileManager.default.createFile(atPath: stateFile, contents: b) }
        note = state.lastNote ?? ""
    }
    func loadRecord(_ file: String) -> DigestRecord? {
        let p = (Self.dir as NSString).appendingPathComponent(file)
        guard let d = FileManager.default.contents(atPath: p) else { return nil }
        return try? JSONDecoder().decode(DigestRecord.self, from: d)
    }
    private func saveRecord(_ r: DigestRecord) {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let b = try? enc.encode(r) { FileManager.default.createFile(atPath: (Self.dir as NSString).appendingPathComponent(r.file), contents: b) }
        latest = r
    }
    func log(_ s: String, now: Date = Date()) {
        try? FileManager.default.createDirectory(atPath: Self.dir, withIntermediateDirectories: true)
        let line = clockFmt.string(from: now) + " " + s + "\n"
        if let h = FileHandle(forWritingAtPath: logFile) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { FileManager.default.createFile(atPath: logFile, contents: Data(line.utf8)) }
        if verbose { print("[digest] " + s); fflush(stdout) }
    }

    // MARK: 定时：每天 23:00 一次，错过了醒来 / 启动时补一次
    static let hour = 23
    static func slot(_ now: Date) -> String {
        let cal = Calendar.current
        let today23 = cal.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        return dayFmt.string(from: now >= today23 ? now : (cal.date(byAdding: .day, value: -1, to: now) ?? now))
    }
    static func nextRun(_ now: Date) -> Date {
        let cal = Calendar.current
        let t = cal.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        return t > now ? t : (cal.date(byAdding: .day, value: 1, to: t) ?? t.addingTimeInterval(86400))
    }

    /// 记忆整合隔多久做一次（按「距上次满 7 天」算，哪天没开机也不会漏）
    static let memEvery: TimeInterval = 7 * 86400
    /// 第一次（升级后）：从现在起算 7 天，不当晚就把全部记忆交给 AI
    private func ensureMemClock(_ now: Date) {
        guard state.memAt == nil else { return }
        state.memAt = now.timeIntervalSince1970
        state.memSig = Self.memSig(Store.shared.data)
        saveState()
    }
    func memDue(_ now: Date) -> Bool { now.timeIntervalSince1970 - (state.memAt ?? now.timeIntervalSince1970) >= Self.memEvery }
    /// 下一次记忆整合大约在哪天
    var memNext: Date? { state.memAt.map { Date(timeIntervalSince1970: $0 + Self.memEvery) } }
    /// 测试用
    func setMemClock(_ d: Date?, clearSig: Bool = false) { state.memAt = d?.timeIntervalSince1970; if clearSig { state.memSig = nil }; saveState() }

    func startScheduler() {
        loadState()
        ensureMemClock(Date())
        // 第一次装好：不补跑，从当晚 23:00 开始
        if state.lastSlot == nil { state.lastSlot = Self.slot(Date()); saveState() }
        check()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }
    /// 到点或醒来时看一眼：这个「晚上 23:00 的格子」还没跑过就跑
    func check(now: Date = Date()) {
        let s = Self.slot(now)
        if state.lastSlot != s {
            state.lastSlot = s; saveState()
            Task { _ = await self.run(manual: false) }
        }
        arm(now)
    }
    private func arm(_ now: Date) {
        timer?.invalidate()
        let t = Timer(fire: Self.nextRun(now), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: 一次整合
    static let recentDays = 7.0

    func snapshot(_ data: DataFile, _ text: String?) -> DigestSnapshot {
        var s = DigestSnapshot()
        for c in data.conversations { s.convs[c.id] = (c.updatedAt ?? "") + "|" + c.status }
        s.checklist = Checklist.sectionHash(text)
        s.lines = text.map { Checklist.pendingLines($0).map { String(Checklist.sha($0).prefix(12)) } } ?? []
        s.mem = Self.memSig(data)
        return s
    }
    static func memSig(_ d: DataFile) -> [String: String] {
        Dictionary((d.memories ?? []).map { ($0.id, String(Checklist.sha($0.group + "|" + $0.text + "|" + ($0.scene ?? "")).prefix(12))) }, uniquingKeysWith: { a, _ in a })
    }
    /// 这次要交给 AI 整合的记忆：有新增或改动的分组整组带上；常驻分组超了上限也整组带上（要压缩）
    static func memToReview(_ d: DataFile, old: [String: String]?) -> [Memory] {
        let all = d.memories ?? []
        let sig = memSig(d)
        var groups = Set(all.filter { old?[$0.id] != sig[$0.id] }.map(\.group))
        let gs = Store.memGroups(d)
        for g in gs where g.always == true && all.filter({ $0.group == g.name }).count > MemoryPrompt.residentLimit { groups.insert(g.name) }
        return Array(all.filter { groups.contains($0.group) }.prefix(120))
    }

    @discardableResult
    func run(manual: Bool, now: Date = Date(), ai: DigestAI? = nil) async -> DigestResult {
        if running { return .skipped("正在整理，等这一轮结束") }
        running = true
        defer { running = false }
        loadState()
        let store = Store.shared
        store.reload(force: true)
        let data = store.data
        let text = Checklist.read()
        let day = dayFmt.string(from: now)
        let snap = snapshot(data, text)

        // 1. 有没有变化（不用 AI）
        let old = state.snapshot
        let changedConvs: [Conv] = data.conversations.filter { c in
            guard old?.convs[c.id] != snap.convs[c.id] else { return false }
            if c.isOpen { return true }
            let t = parseDate(c.doneAt) ?? parseDate(c.updatedAt)
            return t.map { now.timeIntervalSince($0) < Self.recentDays * 86400 } ?? false
        }
        let oldSet = Set(old?.lines ?? [])
        let allLines = text.map { Checklist.pendingLines($0) } ?? []
        let newLines = allLines.filter { !oldSet.contains(String(Checklist.sha($0).prefix(12))) }
        // 记忆：距上次整合满 7 天才看（手动「现在整理一次」也一样）；到期但没有变化的，算这一周整合过了
        ensureMemClock(now)
        let memWasDue = memDue(now)
        var memReview = memWasDue ? Self.memToReview(data, old: state.memSig) : []
        if memWasDue && memReview.count < 2 {
            memReview = []
            state.memAt = now.timeIntervalSince1970; state.memSig = Self.memSig(data); saveState()
            log("\(day) 记忆到了每周整合的时间，但没有要合并的，跳过", now: now)
        }
        if old != nil && old!.convs == snap.convs && old!.checklist == snap.checklist && memReview.isEmpty {
            return finishSkip("\(day) 无变化，跳过", now)
        }
        if changedConvs.isEmpty && newLines.isEmpty && memReview.count < 2 {
            state.snapshot = snap; return finishSkip("\(day) 只有已处理的项被移走，无需整合，跳过", now)
        }

        // 2. 只把增量交给 AI
        let ctx = Self.buildPrompt(changed: changedConvs, all: data.conversations, prior: state.lines,
                                   newLines: newLines, oldLines: allLines.filter { !newLines.contains($0) }, now: now,
                                   memories: memReview.count >= 2 ? memReview : [], memGroups: Store.memGroups(data))
        log("\(day) 有变化：\(changedConvs.count) 个对话、\(newLines.count) 条新待测行，交给 AI 整合", now: now)
        let runner = ai ?? Self.liveAI
        let reply = await runner(ctx.prompt)
        let answer: String
        switch reply {
        case .failure(let e):
            log("整合失败（AI 没跑成）：\(e.msg)；什么都没改", now: now)
            state.lastNote = "\(day) 整理失败：\(e.msg)"; saveState()
            return .failed(e.msg)
        case .success(let t): answer = t
        }
        let plan: AIPlan
        switch DigestParse.plan(answer) {
        case .failure(let e):
            log("整合失败（\(e.msg)）；什么都没改。AI 回答开头：\(answer.prefix(120).replacingOccurrences(of: "\n", with: " "))", now: now)
            state.lastNote = "\(day) 整理失败：\(e.msg)"; saveState()
            return .failed(e.msg)
        case .success(let p): plan = p
        }

        // 3. 应用来执行
        var rec = DigestRecord()
        rec.date = day
        rec.ranAt = clockFmt.string(from: now)
        let aiSummary = Self.stripCounts((plan.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        applyCollapse(plan, ctx, &rec, now: now)
        applyChecklist(plan, ctx, &rec, now: now)
        applyMemory(plan, ctx, &rec, now: now)
        let memLine = (rec.memMerged ?? []).isEmpty ? "" : "记忆整合了 \((rec.memMerged ?? []).count) 处（相近的合成一条）。"
        rec.summary = Self.statsLine(rec) + memLine + (aiSummary.isEmpty ? "" : "\n" + aiSummary)

        // 4. 记下新的「上次结论」和快照（拿改完之后的现状做快照，免得自己的改动下次被当成变化）
        store.reload(force: true)
        let openIds = Set(store.data.conversations.filter { $0.isOpen }.map { $0.id })
        var keepLines: [DigestLine] = []
        for l in plan.lines ?? [] {
            let ids = (l.convs ?? []).compactMap { ctx.conv[$0] }
            if ids.contains(where: openIds.contains) || ids.isEmpty {
                keepLines.append(DigestLine(key: l.key ?? "", title: l.title ?? "", status: l.status ?? "", convs: ids))
            }
        }
        rec.lines = Array(keepLines.prefix(30))
        state.lines = rec.lines
        state.snapshot = snapshot(store.data, Checklist.read())
        if !memReview.isEmpty { state.memAt = now.timeIntervalSince1970; state.memSig = Self.memSig(store.data) }
        rec.file = uniqueFile(day)
        saveRecord(rec)
        state.lastRecord = rec.file
        state.lastNote = "\(day) 整理过：收起 \(rec.collapsed.count) 个对话，合并 \(rec.merged.count) 条待测，移除 \(rec.removed.count) 条" + ((rec.memMerged ?? []).isEmpty ? "" : "，记忆整合 \((rec.memMerged ?? []).count) 处")
        saveState()
        log("整合完成：收起 \(rec.collapsed.count) 个对话；待测合并 \(rec.merged.count) 条、移除 \(rec.removed.count) 条、没对上原文 \(rec.unmatched.count) 条；小结 \(rec.file)", now: now)
        PendingStore.shared.reload()
        return .done(rec)
    }

    private func finishSkip(_ s: String, _ now: Date) -> DigestResult {
        log(s, now: now)
        state.lastNote = s
        saveState()
        return .skipped(s)
    }
    private func uniqueFile(_ day: String) -> String {
        var n = 1, f = day + ".json"
        while FileManager.default.fileExists(atPath: (Self.dir as NSString).appendingPathComponent(f)) { n += 1; f = "\(day)-\(n).json" }
        return f
    }

    // MARK: 提示词
    static func short(_ s: String?, _ n: Int = 90) -> String {
        let t = (s ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }
    static func buildPrompt(changed: [Conv], all: [Conv], prior: [DigestLine], newLines: [String], oldLines: [String], now: Date,
                            memories: [Memory] = [], memGroups: [MemGroup] = []) -> PromptCtx {
        var ctx = PromptCtx(prompt: "")
        var alias: [String: String] = [:]
        func a(_ c: Conv) -> String {
            if let x = alias[c.id] { return x }
            let k = "C\(alias.count + 1)"; alias[c.id] = k; ctx.conv[k] = c.id; return k
        }
        let sortedChanged = changed.sorted { (parseDate($0.updatedAt) ?? .distantPast) > (parseDate($1.updatedAt) ?? .distantPast) }.prefix(60)
        func ts(_ s: String?) -> String { parseDate(s).map { clockFmt.string(from: $0) } ?? "?" }
        func convLine(_ c: Conv) -> String {
            "\(a(c)) | 工作:\(short(c.work, 20)) | 需求:\(short(c.item, 60)) | 标题:\(short(c.title, 60)) | 阶段:\(c.stageValue?.label ?? "无") | \(c.isOpen ? "进行中" : "已结束") | 创建:\(ts(c.createdAt)) | 最近更新:\(ts(c.updatedAt)) | 下一步:\(short(c.next, 50)) | 要测:\(short(c.testWhat, 70))"
        }
        var p = """
        你是桌宠「\(appName)」的「每晚整合」助手。只读，不要调用任何工具，也不要改任何文件；只根据下面给的内容回答。
        现在是 \(clockFmt.string(from: now))。任务：把同一个需求的多个对话归成一条需求线，把同一个需求改了几轮的待测试项合成一条，并找出被后面对话取代的旧对话和旧测试点。

        【上次的结论：已整合好的需求线】（没有就是第一次整理）
        """
        if prior.isEmpty { p += "\n（无）" }
        let priorIds = Set(prior.flatMap { $0.convs })
        let changedIds = Set(changed.map { $0.id })
        let priorConvs = all.filter { priorIds.contains($0.id) && !changedIds.contains($0.id) }
        var priorLine: [String] = []
        for l in prior {
            let ids = l.convs.compactMap { id in all.first(where: { $0.id == id }) }.map { a($0) }
            priorLine.append("- \(l.key) | \(l.title) | \(l.status) | 对话:\(ids.joined(separator: ","))")
        }
        p += (prior.isEmpty ? "" : "\n" + priorLine.joined(separator: "\n"))
        if !priorConvs.isEmpty { p += "\n（其中没变化的对话）\n" + priorConvs.map(convLine).joined(separator: "\n") }
        p += "\n\n【这次新增或变化的对话】（每行开头的 C 数字是对话代号）\n"
        p += sortedChanged.isEmpty ? "（无）" : sortedChanged.map(convLine).joined(separator: "\n")
        p += "\n\n【这次新增的待测试清单行】（每行开头的 L 数字是行代号；格式是「日期 编号 说明（仓库 / 分支）」）\n"
        var lineNo = 0
        func lineLine(_ l: String, full: Bool) -> String {
            lineNo += 1; let k = "L\(lineNo)"; ctx.line[k] = l
            return "\(k) | " + (full ? String(l.dropFirst(Checklist.openMark.count)) : short(String(l.dropFirst(Checklist.openMark.count)), 110))
        }
        let nl = Array(newLines.prefix(80))
        p += nl.isEmpty ? "（无）" : nl.map { lineLine($0, full: true) }.joined(separator: "\n")
        if !nl.isEmpty && !oldLines.isEmpty {
            p += "\n\n【之前已有的待测试清单行】（只在新行和它是同一个需求、需要合并时才引用）\n"
            p += oldLines.suffix(40).map { lineLine($0, full: false) }.joined(separator: "\n")
        }
        if !memories.isEmpty {
            p += "\n\n【记忆】（主人让桌宠长期记着的偏好、规则、经验；每行开头的 M 数字是代号）\n"
            for (i, m) in memories.enumerated() {
                let k = "M\(i + 1)"; ctx.mem[k] = m.id
                let always = memGroups.first { $0.name == m.group }?.always == true
                p += "\(k) | 分组:\(m.group)\(always ? "（每次都带上）" : "") | 内容:\(short(m.text, 400)) | 适用场景:\(short(m.scene, 120).isEmpty ? "一直" : short(m.scene, 120))\n"
            }
        }
        p += """


        【怎么整合】
        1. 需求线：同一个需求的多个对话归成一条（看「需求」字段、标题、工作）；给出最新状态和结论。同一需求线里有重复的对话时，把还在「进行中」、可以收起的那个放进 collapse 的 conv，by 填另一个（已结束或已测完的，或最近更新更晚的那个）；不用管谁先创建。拿不准的不要收。
        2. 待测项：同一个需求改了几轮的，合成一条（内容按最新的写，后面的改动影响前面测试点的，合并并说明）；replaces 里列出它替代的所有行代号（包括它自己对应的那一行）。被后面改动覆盖、已经不需要测的旧测试点，放进 remove。不相关的行不要动，不要出现在 tests 或 remove 里。合并后的 line 保持原格式「- [ ] 日期 编号 说明（仓库 / 分支）」，日期写最新的那次。
        3. 记忆（有【记忆】这一段才做）：同一个分组里说的是同一件事、或同一主题的零散几条，合成一条整合过的结论；内容按最新的写，不同场景的做法都保留，写成「平常 A；某种情况 B」，不能用一次例外覆盖常规做法。replaces 列出被它替代的全部 M 代号（至少两条，或一条写得太长要压缩）。标了「每次都带上」的分组超过 \(MemoryPrompt.residentLimit) 条时，合并相近的把它压到 \(MemoryPrompt.residentLimit) 条以内，但不要丢掉任何一条规则。不相关的、已经精简的不要动，不要出现在 memory 里。拿不准是不是同一件事的不合并。
        4. summary：写给主人看的一小段话（不超过 200 字，说人话，不要堆代号）：还剩哪些没处理、今天合并或收起了哪些需求、记忆整合了哪些主题。不要写收起、合并、移除了几个几条这类数字（应用会按实际执行结果自己写在最前面）。

        【输出】只输出一个 JSON 对象，不要任何其他文字，格式如下（没有的项给空数组）：
        {"lines":[{"key":"需求简称","title":"需求一句话","status":"最新状态和结论","convs":["C1","C2"]}],
         "collapse":[{"conv":"C1","by":"C2","reason":"一句话原因"}],
         "tests":[{"replaces":["L1","L2"],"line":"- [ ] 2026-12-10 编号 说明（仓库 / 分支）","testWhat":"要测什么，一句话（仓库 / 分支）","convs":["C2"]}],
         "remove":[{"line":"L3","reason":"一句话原因"}],
         "memory":[{"replaces":["M1","M2"],"group":"分组名","text":"合并后的完整内容","scene":"适用场景，没有就空","reason":"一句话原因"}],
         "summary":"给主人看的小结"}
        lines 要包含上次的结论里仍然有效的需求线（更新后的）加这次新增的。
        """
        ctx.prompt = p
        return ctx
    }

    // MARK: 执行：收起重复的对话
    /// 收起规则（不看谁先开）：同一需求线里，A 还开着，并且 B 已结束（done 或已测完），或 B 比 A 动得更晚，就收起 A。
    /// 两个都开着时收起最近没动的那个（AI 方向给反了就倒过来）。都不满足就不收，记日志。
    /// 返回 (要收起的, 取代它的, 方式)；方式 done = 已在 B 里完成，continued = 已被 B 接着推进。nil 表示不收，附原因。
    static func collapseDecision(_ a: Conv, _ b: Conv) -> (fold: Conv, by: Conv, how: String)? {
        func finished(_ c: Conv) -> Bool { !c.isOpen || c.stageValue == .tested }
        let ta = parseDate(a.updatedAt) ?? .distantPast, tb = parseDate(b.updatedAt) ?? .distantPast
        if a.isOpen && (finished(b) || tb > ta) { return (a, b, finished(b) ? "done" : "continued") }
        // 两个都开着、但 A 动得更晚：收起最近没动的 B
        if a.isOpen && b.isOpen && ta > tb { return (b, a, finished(a) ? "done" : "continued") }
        return nil
    }
    static func collapseText(_ c: DigestCollapse) -> String {
        c.how == "continued" ? "「\(c.title)」已被「\(c.byTitle)」接着推进，已收起" : "「\(c.title)」已在「\(c.byTitle)」里完成，已收起"
    }

    private func applyCollapse(_ plan: AIPlan, _ ctx: PromptCtx, _ rec: inout DigestRecord, now: Date) {
        let store = Store.shared
        var picked: [(conv: Conv, by: Conv, how: String, reason: String)] = []
        var seen = Set<String>()
        for c in plan.collapse ?? [] {
            guard let ca = c.conv, let ba = c.by, let cid = ctx.conv[ca], let bid = ctx.conv[ba], cid != bid,
                  let a = store.data.conversations.first(where: { $0.id == cid }),
                  let b = store.data.conversations.first(where: { $0.id == bid }) else {
                log("忽略一条收起建议（对不上代号）：\(c.conv ?? "?") → \(c.by ?? "?")", now: now); continue
            }
            guard let d = Self.collapseDecision(a, b) else {
                let why = !a.isOpen ? "要收的这个已经结束了" : "两个都开着、都没结束，最近更新时间一样，分不出该收哪个"
                log("忽略收起建议：\(a.title) → \(b.title)，\(why)", now: now); continue
            }
            if state.keepOpen.contains(d.fold.id) { log("忽略收起建议：\(d.fold.title) 被主人撤销过收起，不再自动收", now: now); continue }
            if seen.contains(d.fold.id) { continue }
            seen.insert(d.fold.id)
            picked.append((d.fold, d.by, d.how, (c.reason ?? "").trimmingCharacters(in: .whitespaces)))
        }
        // 被收起的不能同时是别人的「取代者」
        picked = picked.filter { p in
            if seen.contains(p.by.id) { log("忽略收起建议：\(p.conv.title) 的取代者 \(p.by.title) 自己也要被收起", now: now); return false }
            return true
        }
        guard !picked.isEmpty else { return }
        let stamp = nowString()
        var done: [(conv: Conv, by: Conv, how: String, reason: String)] = []
        store.mutate { d in
            for p in picked {
                guard let i = d.conversations.firstIndex(where: { $0.id == p.conv.id }), d.conversations[i].isOpen else { continue }
                let why = p.reason.isEmpty ? (p.how == "done" ? "同一个需求已在另一个对话里完成" : "同一个需求已在另一个对话里接着推进") : p.reason
                d.conversations[i].status = "done"; d.conversations[i].doneAt = stamp
                d.conversations[i].foldedBy = p.by.id
                d.conversations[i].foldedWhy = why
                d.conversations[i].foldedAt = stamp
                done.append((p.conv, p.by, p.how, why))
            }
        }
        for p in done {
            rec.collapsed.append(DigestCollapse(conv: p.conv.id, by: p.by.id, title: p.conv.title, byTitle: p.by.title, reason: p.reason, how: p.how))
        }
    }

    // MARK: 小结开头的数字：由应用按实际执行结果写
    static func statsLine(_ r: DigestRecord) -> String {
        "今晚实际：收起 \(r.collapsed.count) 个重复对话，待测合并 \(r.merged.count) 条、移除 \(r.removed.count) 条、没对上原文 \(r.unmatched.count) 条。"
    }
    /// 去掉 AI 正文里说「收起/合并/移除了几个几条」的句子（AI 在应用把关之前写的，数字不可信）
    static func stripCounts(_ s: String) -> String {
        var parts: [String] = [], cur = ""
        for ch in s { cur.append(ch); if "。；;！!？?\n".contains(ch) { parts.append(cur); cur = "" } }
        if !cur.isEmpty { parts.append(cur) }
        let verb = #"(收起|收了|合并|合成|移除|删了|删掉|删除|去掉)"#
        let num = #"([0-9０-９]+|[一二两三四五六七八九十几]+)\s*(个|条|处|项|对)"#
        let kept = parts.filter { p in !(p.range(of: verb, options: .regularExpression) != nil && p.range(of: num, options: .regularExpression) != nil) }
        var out = kept.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasSuffix("；") || out.hasSuffix(";") { out = String(out.dropLast()) + "。" }
        return out
    }

    // MARK: 执行：改写待测试清单
    private func mergedLine(_ ai: String, olds: [String]) -> (line: String, note: String) {
        var body = ai.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("- [ ] ") { body = String(body.dropFirst(6)) } else if body.hasPrefix("- ") { body = String(body.dropFirst(2)) }
        let ownDate = Checklist.parse(Checklist.openMark + body)
        body = ownDate.body
        let dates = olds.compactMap { Checklist.parse($0).date }
        let latest = dates.max() ?? ownDate.date ?? dayFmt.string(from: Date())
        var note = ""
        if Set(dates).count >= 2 && !body.contains("又改过") {
            note = "\(latest.dropFirst(5)) 又改过"
            body += "（\(note)）"
        }
        return (Checklist.openMark + latest + " " + body, note)
    }

    private func backupChecklist(now: Date) -> String? {
        guard FileManager.default.fileExists(atPath: Checklist.path) else { return nil }
        try? FileManager.default.createDirectory(atPath: Self.backupDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let dst = (Self.backupDir as NSString).appendingPathComponent("待测试清单-" + f.string(from: now) + ".md")
        try? FileManager.default.removeItem(atPath: dst)
        guard (try? FileManager.default.copyItem(atPath: Checklist.path, toPath: dst)) != nil else { return nil }
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: Self.backupDir)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        for n in all.dropLast(14) { try? FileManager.default.removeItem(atPath: (Self.backupDir as NSString).appendingPathComponent(n)) }
        return dst
    }

    private func applyChecklist(_ plan: AIPlan, _ ctx: PromptCtx, _ rec: inout DigestRecord, now: Date) {
        let tests = plan.tests ?? [], removes = plan.remove ?? []
        guard !tests.isEmpty || !removes.isEmpty, let text = Checklist.read() else { return }
        var lines = Checklist.split(text)
        guard let range = Checklist.pendingRange(lines) else { rec.unmatched.append("清单里找不到「待测试」段落，没改"); return }
        var used = Set<Int>()
        func find(_ k: String) -> String? {
            guard let orig = ctx.line[k], let i = range.first(where: { !used.contains($0) && lines[$0] == orig }) else { return nil }
            used.insert(i); return orig
        }
        struct M { var olds: [String]; var ai: String; var convs: [String]; var testWhat: String? }
        var ms: [M] = []
        var rms: [(text: String, why: String)] = []
        for t in tests {
            let olds = (t.replaces ?? []).compactMap { find($0) }
            guard !olds.isEmpty, let ai = t.line, !ai.trimmingCharacters(in: .whitespaces).isEmpty else {
                rec.unmatched.append("（没对上清单原文，没动）" + Self.short(t.line, 100)); continue
            }
            ms.append(M(olds: olds, ai: ai, convs: t.convs ?? [], testWhat: t.testWhat))
        }
        for r in removes {
            guard let k = r.line, let orig = find(k) else { rec.unmatched.append("（没对上清单原文，没删）" + Self.short(r.line, 100)); continue }
            rms.append((orig, r.reason ?? ""))
        }
        guard !ms.isEmpty || !rms.isEmpty else { return }
        guard let bk = backupChecklist(now: now) else { rec.unmatched.append("备份清单失败，没改清单"); return }
        // 备份之后重读一遍再改，防止这几秒里别人追加了内容；按原文重新找位置
        guard let fresh = Checklist.read() else { return }
        lines = Checklist.split(fresh)
        guard let r2 = Checklist.pendingRange(lines) else { return }
        var u2 = Set<Int>(), drop = Set<Int>()
        func locate(_ s: String) -> Int? {
            guard let i = r2.first(where: { !u2.contains($0) && lines[$0] == s }) else { return nil }
            u2.insert(i); return i
        }
        var applied: [M] = []
        for m in ms {
            let idx = m.olds.compactMap(locate)
            guard let first = idx.min() else { rec.unmatched.append("（清单刚被改过，没对上，没动）" + Self.short(m.ai, 100)); continue }
            let olds = idx.sorted().map { lines[$0] }
            let r = mergedLine(m.ai, olds: olds)
            for i in idx where i != first { drop.insert(i) }
            lines[first] = r.line
            rec.merged.append(DigestMerge(newLine: r.line, oldLines: olds, note: r.note))
            applied.append(M(olds: olds, ai: r.line, convs: m.convs, testWhat: m.testWhat))
        }
        for r in rms {
            guard let i = locate(r.text) else { continue }
            drop.insert(i); rec.removed.append(DigestRemove(line: r.text, reason: r.why))
        }
        guard !rec.merged.isEmpty || !rec.removed.isEmpty else { return }
        let out = lines.enumerated().filter { !drop.contains($0.offset) }.map { $0.element }.joined(separator: "\n")
        guard Checklist.atomicWrite(out) else { rec.unmatched.append("写清单失败，已保持原样"); rec.merged = []; rec.removed = []; return }
        rec.backup = bk
        rec.fileHashAfter = Checklist.sha(out)
        // 对话里的「要测什么」也按整合后的内容更新
        var before: [String: String] = [:]
        Store.shared.mutate { d in
            for m in applied {
                let tw = (m.testWhat?.isEmpty == false ? m.testWhat! : Checklist.parse(m.ai).body)
                for k in m.convs {
                    guard let id = ctx.conv[k], let i = d.conversations.firstIndex(where: { $0.id == id }), d.conversations[i].stageValue == .test else { continue }
                    if before[id] == nil { before[id] = d.conversations[i].testWhat ?? "" }
                    d.conversations[i].testWhat = tw
                }
            }
        }
        rec.testWhatBefore = before
    }

    // MARK: 执行：合并记忆
    private func applyMemory(_ plan: AIPlan, _ ctx: PromptCtx, _ rec: inout DigestRecord, now: Date) {
        let store = Store.shared
        var used = Set<String>()
        var out: [DigestMemMerge] = []
        for m in plan.memory ?? [] {
            let ids = (m.replaces ?? []).compactMap { ctx.mem[$0] }.filter { !used.contains($0) }
            let text = (m.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let olds = store.memories.filter { ids.contains($0.id) }
            guard !olds.isEmpty, !text.isEmpty else { log("忽略一条记忆合并建议（对不上代号或没有内容）：\(m.replaces ?? [])", now: now); continue }
            if olds.count == 1 && olds[0].text == text && (olds[0].scene ?? "") == (m.scene ?? "") { continue }
            let group = (m.group ?? "").isEmpty ? olds[0].group : m.group!
            let note = olds.count == 1 ? "每晚整合：精简了一条记忆" : "每晚整合：\(olds.count) 条合成一条"
            guard let lg = store.mergeMemories(olds.map(\.id), group: group, text: text, scene: m.scene, from: "每晚整合", note: note) else { continue }
            used.formUnion(ids)
            out.append(DigestMemMerge(log: lg, group: store.memories.first { $0.id == store.memLogEntry(lg)?.after.first }?.group ?? group,
                                      text: text, olds: olds.map(\.text), reason: m.reason ?? ""))
        }
        if !out.isEmpty { rec.memMerged = out }
    }

    func undoMemMerge(_ log: String) {
        guard var r = latest, var l = r.memMerged, let i = l.firstIndex(where: { $0.log == log && !$0.undone }) else { return }
        Store.shared.undoMemory(log)
        l[i].undone = true
        r.memMerged = l
        state.snapshot = snapshot(Store.shared.data, Checklist.read())
        saveRecord(r); saveState()
        self.log("撤销记忆合并：\(l[i].text.prefix(40))")
    }

    // MARK: 撤销
    func undoCollapse(_ conv: String) {
        guard var r = latest, let i = r.collapsed.firstIndex(where: { $0.conv == conv && !$0.undone }) else { return }
        Store.shared.mutate { d in
            if let k = d.conversations.firstIndex(where: { $0.id == conv }) {
                d.conversations[k].status = "open"; d.conversations[k].doneAt = nil
                d.conversations[k].foldedBy = nil; d.conversations[k].foldedWhy = nil; d.conversations[k].foldedAt = nil
            }
        }
        r.collapsed[i].undone = true
        if !state.keepOpen.contains(conv) { state.keepOpen.append(conv) }
        // 撤销也是我们自己的改动，更新快照，别在下次被当成「有变化」
        state.snapshot = snapshot(Store.shared.data, Checklist.read())
        saveRecord(r); saveState()
        log("撤销收起：\(r.collapsed[i].title)")
    }

    /// 撤销对清单的改写。返回说明文字。
    @discardableResult
    func undoChecklist() -> String {
        guard var r = latest, !r.checklistUndone, r.fileHashAfter != nil else { return "没有可撤销的清单改动" }
        guard let cur = Checklist.read() else { return "清单文件不见了，没法撤销" }
        var msg = ""
        if Checklist.sha(cur) == r.fileHashAfter, let b = r.backup, let old = try? String(contentsOfFile: b, encoding: .utf8) {
            // 清单自从整合后没被别人改过：直接用备份恢复
            guard Checklist.atomicWrite(old) else { return "写清单失败，没撤销" }
            msg = "清单没被别人改过，已用备份整份恢复"
        } else {
            // 被别人改过：只恢复被替换、被移除的那几行
            var lines = Checklist.split(cur)
            guard let range = Checklist.pendingRange(lines) else { return "清单里找不到「待测试」段落，没撤销" }
            var restored = 0
            for m in r.merged where !m.undone {
                if let i = (range.lowerBound..<min(range.upperBound, lines.count)).first(where: { lines[$0] == m.newLine }) {
                    lines.replaceSubrange(i...i, with: m.oldLines); restored += 1
                }
            }
            var back = r.removed.filter { !$0.undone }.map { $0.line }
            if !back.isEmpty, let rg = Checklist.pendingRange(lines) {
                var end = rg.upperBound
                while end > rg.lowerBound && lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
                lines.insert(contentsOf: back, at: end); restored += back.count; back = []
            }
            guard Checklist.atomicWrite(lines.joined(separator: "\n")) else { return "写清单失败，没撤销" }
            msg = "清单在整合后被别人改过，只恢复了被替换和被移除的 \(restored) 处，其余保持现状"
        }
        Store.shared.mutate { d in
            for (id, w) in r.testWhatBefore { if let i = d.conversations.firstIndex(where: { $0.id == id }) { d.conversations[i].testWhat = w.isEmpty ? nil : w } }
        }
        r.checklistUndone = true
        for i in r.merged.indices { r.merged[i].undone = true }
        for i in r.removed.indices { r.removed[i].undone = true }
        state.snapshot = snapshot(Store.shared.data, Checklist.read())
        saveRecord(r); saveState()
        PendingStore.shared.reload()
        log("撤销清单改写：" + msg)
        return msg
    }

    // MARK: 真正调 AI（设置里选的默认 AI，只读：只放开读文件和搜索）
    static let liveAI: DigestAI = { prompt in
        let cwd = (AI.root as NSString).appendingPathComponent("digest")
        try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        guard let o = await AIRunner.ask(prompt, cwd: cwd, timeout: 600) else { return .failure(AIError(msg: AIPrefs.noneMsg)) }
        if o.timedOut { return .failure(AIError(msg: "超过 10 分钟没跑完，已停止")) }
        if let e = o.error, o.text.isEmpty || o.runtime != .kiro { return .failure(AIError(msg: e)) }
        if o.text.isEmpty { return .failure(AIError(msg: o.problem ?? "没有回答")) }
        return .success(o.text)
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
