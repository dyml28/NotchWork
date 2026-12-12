import Combine
import Foundation

// 主题卡片：本机 AI 把「对话」页和「待测」页的条目归成少量主题卡片（同一类要主人做的事）。
// 有新条目进来就增量归类（只把新的和变了的交给 AI），结果缓存在 topics.json；AI 在后台跑，失败就退回逐条列表。
// 卡片上一次回复：AI 拆成发给每个对话的话（待测卡片还会拆出要勾掉哪几条），先给主人预览，确认后才发。

enum TopicKind: String, Codable, CaseIterable { case conv, test }

struct TopicSent: Codable, Hashable {
    var to: String
    var text: String
    var ok: Bool = true
}
struct TopicSentBatch: Codable, Hashable {
    var at: Date
    var list: [TopicSent]
}

struct TopicCard: Codable, Identifiable, Hashable {
    var id: String
    var kind: TopicKind
    var title: String
    var summary: String
    /// 条目的键：对话用对话编号；待测用 TopicItem.key
    var items: [String]
    var updatedAt: Date = Date()
    var sent: [TopicSentBatch] = []
}

struct TopicCache: Codable {
    var cards: [TopicCard] = []
    /// 条目归类时的样子（标题、下一步、谁在动……），变了就再交给 AI 看一次
    var fp: [String: String] = [:]
    var lastError: [String: String] = [:]
    var lastRun: [String: Date] = [:]
}

/// 卡片里的一条：对话或待测项
struct TopicItem: Identifiable, Hashable {
    var key: String
    var kind: TopicKind
    var title: String
    var fp: String
    var conv: Conv?
    var pending: PendingItem?
    var id: String { key }
    var waitingMe: Bool { conv?.waitingMe ?? true }
}

// MARK: - 拆分回复的预览

enum TopicAction: String, Codable { case reply, done, issue }

struct TopicPart: Identifiable, Hashable {
    var id = UUID().uuidString
    var action: TopicAction
    /// 待测项（done / issue）
    var item: String?
    /// 发给哪个对话（reply / issue）；nil 表示还没选
    var conv: String?
    var text: String
    /// AI 拆不清归属的那句
    var unclear: Bool = false
}

struct TopicDraft: Hashable {
    enum Phase: Hashable { case composing, splitting, preview, sending }
    var phase: Phase = .composing
    var text: String = ""
    var parts: [TopicPart] = []
    var note: String = ""
}

// MARK: - 存储和后台归类

@MainActor
final class TopicStore: ObservableObject {
    static let shared = TopicStore()
    @Published private(set) var cache = TopicCache()
    @Published private(set) var running: Set<TopicKind> = []
    @Published var drafts: [String: TopicDraft] = [:]
    /// 截图 / 测试：替换真正的 AI
    var ai: DigestAI = TopicStore.kiroAI
    /// 截图用：不自动跑 AI
    var paused = false
    private var dirty: Set<TopicKind> = []
    private var bag = Set<AnyCancellable>()
    private var started = false
    private var failedSig: [TopicKind: (sig: String, at: Date)] = [:]

    static var file: String { (Paths.home as NSString).appendingPathComponent("topics.json") }

    init() { load() }

    func load() {
        if let d = FileManager.default.contents(atPath: Self.file) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            if let c = try? dec.decode(TopicCache.self, from: d) { cache = c }
        }
    }
    private func save() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]; enc.dateEncodingStrategy = .iso8601
        if let b = try? enc.encode(cache) {
            let tmp = Self.file + ".tmp"
            FileManager.default.createFile(atPath: tmp, contents: b)
            if (try? FileManager.default.replaceItemAt(URL(fileURLWithPath: Self.file), withItemAt: URL(fileURLWithPath: tmp))) == nil {
                try? FileManager.default.moveItem(atPath: tmp, toPath: Self.file)
            }
        }
    }
    func setDemo(_ c: TopicCache) { cache = c }

    /// 盯着对话和待测的变化：停 6 秒没有新变化再归类，免得一连串登记各触发一次
    func start() {
        guard !started else { return }
        started = true
        Store.shared.$data.map { _ in () }.merge(with: PendingStore.shared.$items.map { _ in () })
            .debounce(for: .seconds(6), scheduler: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.kick() } }
            .store(in: &bag)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.kick() }
    }

    func kick() {
        guard !paused else { return }
        for k in TopicKind.allCases { Task { await self.sync(k) } }
    }

    // MARK: 条目
    func items(_ k: TopicKind) -> [TopicItem] {
        switch k {
        case .conv:
            return Store.shared.sorted(Store.shared.open).map { c in
                TopicItem(key: c.id, kind: .conv, title: c.title,
                          fp: [c.title, c.next ?? "", c.who, c.stage ?? "", c.work].joined(separator: "|"), conv: c)
            }
        case .test:
            return PendingStore.shared.items.map { p in
                TopicItem(key: Self.pendingKey(p), kind: .test, title: p.text, fp: p.text, conv: nil, pending: p)
            }
        }
    }
    static func pendingKey(_ p: PendingItem) -> String {
        if let c = p.convId { return "C-" + c }
        return "L-" + String(Checklist.sha(p.raw ?? p.text).prefix(12))
    }
    func cards(_ k: TopicKind) -> [TopicCard] { cache.cards.filter { $0.kind == k } }
    func card(_ id: String) -> TopicCard? { cache.cards.first { $0.id == id } }
    func error(_ k: TopicKind) -> String? { cache.lastError[k.rawValue] }

    // MARK: 增量归类
    /// force：不管缓存，全部重新归一次（「重新归类」按钮）
    func sync(_ k: TopicKind, force: Bool = false) async {
        if running.contains(k) { dirty.insert(k); return }
        let items = self.items(k)
        let byKey = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // 1. 不用 AI：去掉已经没了的条目、空卡片
        var changedCache = false
        for i in cache.cards.indices where cache.cards[i].kind == k {
            let before = cache.cards[i].items
            cache.cards[i].items = before.filter { byKey[$0] != nil }
            if cache.cards[i].items != before { changedCache = true }
        }
        let n0 = cache.cards.count
        cache.cards.removeAll { $0.kind == k && $0.items.isEmpty }
        if cache.cards.count != n0 { changedCache = true }
        let placed = Set(cards(k).flatMap { $0.items })
        var fresh = items.filter { !placed.contains($0.key) || cache.fp[$0.key] != $0.fp }
        if !force && fresh.isEmpty { if changedCache { save() }; return }
        let unplaced = items.filter { !placed.contains($0.key) }.count
        let full = force || cards(k).isEmpty || unplaced * 10 > max(1, items.count) * 6
        if full { fresh = items }
        if items.isEmpty { if changedCache { save() }; return }
        // 同一批条目刚失败过：10 分钟内不再重试（等主人点「重试」或有新变化）
        let sig = fresh.map { $0.key + $0.fp }.joined(separator: ",")
        if !force, let f = failedSig[k], f.sig == sig, Date().timeIntervalSince(f.at) < 600 { if changedCache { save() }; return }
        if changedCache { save() }

        running.insert(k)
        defer {
            running.remove(k)
            if dirty.remove(k) != nil { Task { await self.sync(k) } }
        }
        let ctx = Self.classifyPrompt(k, existing: full ? [] : cards(k), byKey: byKey, fresh: fresh)
        let r = await ai(ctx.prompt)
        let plan: ClassifyPlan
        switch r {
        case .failure(let e): fail(k, "本机 AI 没跑成：" + e.msg, sig); return
        case .success(let t):
            guard let p = Self.parseClassify(t) else { fail(k, "本机 AI 的回答看不懂", sig); return }
            plan = p
        }
        // 2. 应用：AI 回答期间条目可能又变了，以现在的为准
        let now = self.items(k)
        let live = Set(now.map { $0.key })
        var cards = full ? [] : cache.cards.filter { $0.kind == k }
        var moved = Set<String>()
        for c in plan.cards ?? [] {
            let adds = (c.add ?? []).compactMap { ctx.alias[$0] }.filter { live.contains($0) && !moved.contains($0) }
            moved.formUnion(adds)
            let title = Self.clip(c.title, 24), sum = Self.clip(c.summary, 160)
            if let ck = c.card, let cid = ctx.cardAlias[ck], let i = cards.firstIndex(where: { $0.id == cid }) {
                for j in cards.indices { cards[j].items.removeAll { adds.contains($0) } }
                cards[i].items += adds
                if !title.isEmpty { cards[i].title = title }
                if !sum.isEmpty { cards[i].summary = sum }
                cards[i].updatedAt = Date()
            } else if !adds.isEmpty {
                for j in cards.indices { cards[j].items.removeAll { adds.contains($0) } }
                cards.append(TopicCard(id: String(UUID().uuidString.prefix(8)).lowercased(), kind: k,
                                       title: title.isEmpty ? "其他" : title, summary: sum, items: adds))
            }
        }
        // 全量重排时，旧卡片上的「发给了谁」按标题接着保留
        if full {
            for i in cards.indices { if let old = cache.cards.first(where: { $0.kind == k && $0.title == cards[i].title }) { cards[i].sent = old.sent; cards[i].id = old.id } }
        }
        cards.removeAll { $0.items.isEmpty }
        // AI 漏掉的条目不能丢：放进「其他」卡片
        let inCards = Set(cards.flatMap { $0.items })
        let left = fresh.map { $0.key }.filter { live.contains($0) && !inCards.contains($0) }
        if !left.isEmpty {
            if let i = cards.firstIndex(where: { $0.title == "其他" }) { cards[i].items += left }
            else { cards.append(TopicCard(id: String(UUID().uuidString.prefix(8)).lowercased(), kind: k, title: "其他",
                                          summary: "没归进别的卡片的几条，逐条看一下。", items: left)) }
            moved.formUnion(left)
        }
        // 卡片里按页面原来的顺序排（等我的、挂得久的在前）
        let order = Dictionary(now.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        for i in cards.indices { cards[i].items.sort { (order[$0] ?? 0) < (order[$1] ?? 0) } }
        cache.cards = cache.cards.filter { $0.kind != k } + cards
        let freshKeys = Set(fresh.map { $0.key })
        let nowIn = Set(cards.flatMap { $0.items })
        for it in now where freshKeys.contains(it.key) && nowIn.contains(it.key) {
            cache.fp[it.key] = (byKey[it.key] ?? it).fp
        }
        let allKeys = Set(self.items(.conv).map { $0.key } + self.items(.test).map { $0.key })
        cache.fp = cache.fp.filter { allKeys.contains($0.key) }
        cache.lastError[k.rawValue] = nil
        cache.lastRun[k.rawValue] = Date()
        failedSig[k] = nil
        save()
    }

    private func fail(_ k: TopicKind, _ msg: String, _ sig: String) {
        cache.lastError[k.rawValue] = msg
        failedSig[k] = (sig, Date())
        save()
    }

    // MARK: 提示词：归类
    struct ClassifyPlan: Codable {
        struct C: Codable { var card: String?; var title: String?; var summary: String?; var add: [String]? }
        var cards: [C]?
    }
    struct ClassifyCtx { var prompt: String; var alias: [String: String] = [:]; var cardAlias: [String: String] = [:] }

    static func clip(_ s: String?, _ n: Int) -> String {
        let t = (s ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }
    static func itemLine(_ it: TopicItem, _ a: String) -> String {
        if let c = it.conv {
            let m = parseDate(c.createdAt).map { Date().timeIntervalSince($0) / 60 } ?? 0
            return "\(a) | \(c.waitingMe ? "等我" : "AI 在做") | 工作:\(clip(c.work, 16)) | 标题:\(clip(c.title, 60)) | 下一步:\(clip(c.next, 60)) | 阶段:\(c.stageValue?.label ?? "无") | \(Age.label(m))"
        }
        let p = it.pending
        return "\(a) | \(clip(it.title, 120)) | \(Age.label(p?.minutes ?? 0, dayOnly: p?.dayOnly ?? true))"
    }

    static func classifyPrompt(_ k: TopicKind, existing: [TopicCard], byKey: [String: TopicItem], fresh: [TopicItem]) -> ClassifyCtx {
        var ctx = ClassifyCtx(prompt: "")
        let pre = k == .conv ? "C" : "T"
        var n = 0
        func a(_ key: String) -> String { n += 1; let x = "\(pre)\(n)"; ctx.alias[x] = key; return x }
        let what = k == .conv ? "还在进行中的 AI 对话" : "待测试项"
        let examples = k == .conv
            ? "「这几个等你在桌宠里实测」「这几个等你拍板方案」「这个项目的几个 MR 等你找人合并」「AI 还在做，先不用管」"
            : "「桌宠这几项在桌面上点一遍」「这几个 MR 合了部署后到 SIT 验证」「这个项目这几项在页面上走一遍流程」"
        var p = """
        你是个人工作台的「主题卡片」助手。只读，不要调用任何工具，也不要改任何文件；只根据下面给的内容回答。
        任务：把主人的\(what)归成少量主题卡片，方便他一次看完、一次处理。
        归类依据：要主人做的同一类事、同一个关注点，不要求是同一个需求，例如\(examples)。不要只因为项目不同就拆开，也不要把所有条目塞进一张。
        卡片一般 3~6 张，条目很多时最多 8 张。
        每张卡片：title 不超过 14 个字，说清是哪一类事；summary 两三句话（不超过 90 字），说清要主人做什么、先做哪个，说人话，不要写代号。
        """
        if !existing.isEmpty {
            p += "\n\n【已有的卡片】（K 开头是卡片代号，下面缩进的是卡片里已有的条目）\n"
            for (i, c) in existing.enumerated() {
                let ck = "K\(i + 1)"; ctx.cardAlias[ck] = c.id
                p += "\(ck) | \(c.title) | \(c.summary)\n"
                for key in c.items where !fresh.contains(where: { $0.key == key }) {
                    if let it = byKey[key] { p += "  " + itemLine(it, a(key)) + "\n" }
                }
            }
            p += "\n【新进来或有变化的条目】（每个都要放进一张卡片：已有的 K 卡片，或新建）\n"
        } else {
            p += "\n\n【全部条目】（每个都要放进且只放进一张卡片）\n"
        }
        p += fresh.map { itemLine($0, a($0.key)) }.joined(separator: "\n")
        p += """


        【输出】只输出一个 JSON 对象，不要任何其他文字：
        {"cards":[{"card":"K1","title":"卡片标题","summary":"要主人做什么","add":["\(pre)5"]},{"card":"new","title":"…","summary":"…","add":["\(pre)6","\(pre)7"]}]}
        card 填已有卡片的代号，或填 new 表示新建。add 里写这次放进这张卡片的条目代号。
        """
        if !existing.isEmpty { p += "\n只列出要放进新条目的卡片；已有卡片加了条目时，按加入后的全部条目重写 summary。没有变化的已有卡片不用列出。" }
        ctx.prompt = p
        return ctx
    }

    static func json(_ text: String) -> Data? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b else { return nil }
        return Data(String(text[a...b]).utf8)
    }
    static func parseClassify(_ text: String) -> ClassifyPlan? {
        guard let d = json(text), let p = try? JSONDecoder().decode(ClassifyPlan.self, from: d), p.cards != nil else { return nil }
        return p
    }

    // MARK: 拆分回复
    struct SplitPlan: Codable {
        struct P: Codable { var to: Int?; var item: Int?; var action: String?; var text: String?; var conv: String? }
        struct U: Codable { var text: String?; var guess: Int? }
        var parts: [P]?
        var unclear: [U]?
    }

    /// 待测项转成问题时可以发去的对话：进行中的，加上 14 天内结束的有需求的
    func issueCandidates(_ card: TopicCard) -> [Conv] {
        let all = Store.shared.data.conversations
        let recent = all.filter { c in
            if c.isOpen { return true }
            guard c.item != nil || c.testWhat != nil else { return false }
            return (parseDate(c.doneAt) ?? parseDate(c.updatedAt)).map { Date().timeIntervalSince($0) < 14 * 86400 } ?? false
        }
        let lines = card.items.compactMap { k in items(.test).first { $0.key == k }?.title }
        func score(_ c: Conv) -> Int {
            var s = c.isOpen ? 1 : 0
            if c.stageValue == .test { s += 2 }
            if let code = PendingStore.code(c.item), lines.contains(where: { $0.contains(code) }) { s += 10 }
            return s
        }
        return Array(recent.sorted { score($0) > score($1) }.prefix(40))
    }

    func splitPrompt(_ card: TopicCard, text: String, convs: [Conv]) -> (prompt: String, items: [TopicItem]) {
        let its = card.items.compactMap { k in items(card.kind).first { $0.key == k } }
        var p = """
        你是个人工作台的「拆分回复」助手。只读，不要调用任何工具，也不要改任何文件；只根据下面给的内容回答。
        主人在一张主题卡片上写了一段话，可能同时回了卡片里好几条。把它拆开。
        卡片：\(card.title)。\(card.summary)

        """
        if card.kind == .conv {
            p += "【卡片里的对话】（开头的数字是编号）\n"
            for (i, it) in its.enumerated() {
                let c = it.conv
                p += "\(i + 1) | 标题:\(Self.clip(c?.title, 60)) | 等主人做的:\(Self.clip(c?.next, 70)) | 工作:\(Self.clip(c?.work, 16))\n"
            }
            p += """

            【主人写的】
            \(text)

            【怎么拆】
            - 每段写成直接发给那个对话的话，保留主人的原意和关键信息（数字、名字、取舍），去掉「1、」这种编号前缀；不要添加主人没说的要求。
            - 一句话同时适用于几个对话（比如「都先别合」「这几个都按第一种来」），给每个都发一份。
            - 主人没提到的对话不要发。
            - 判断不了是对哪个对话说的句子放进 unclear，guess 填你觉得最可能的编号（没把握就不填），不要硬猜进 parts。
            【输出】只输出一个 JSON 对象，不要任何其他文字：
            {"parts":[{"to":1,"text":"发给 1 号对话的话"}],"unclear":[{"text":"拆不清的那句","guess":2}]}
            """
        } else {
            p += "【卡片里的待测项】（开头的数字是编号）\n"
            for (i, it) in its.enumerated() { p += "\(i + 1) | \(Self.clip(it.title, 140))\n" }
            p += "\n【可以把问题发回去的对话】（C 开头是代号）\n"
            for (i, c) in convs.enumerated() {
                p += "C\(i + 1) | 标题:\(Self.clip(c.title, 50)) | 需求:\(Self.clip(c.item, 50)) | 要测:\(Self.clip(c.testWhat, 60)) | \(c.isOpen ? "进行中" : "已结束")\n"
            }
            p += """

            【主人写的】
            \(text)

            【怎么拆】
            - 主人说测完了、通过、没问题的条目：{"item":编号,"action":"done"}。说「都测完了」就每条一个。
            - 主人说有问题的条目：{"item":编号,"action":"issue","text":"发给做这个需求的对话的话：哪一条测出了什么问题，用主人的原话","conv":"C3"}；conv 选做这个需求的对话（看需求编号、说明、仓库），对不上就不填。
            - 主人没提到的条目不要列。判断不了是说哪一条的句子放进 unclear，guess 填最可能的编号（没把握就不填）。
            【输出】只输出一个 JSON 对象，不要任何其他文字：
            {"parts":[{"item":1,"action":"done"},{"item":2,"action":"issue","text":"…","conv":"C3"}],"unclear":[{"text":"…","guess":2}]}
            """
        }
        return (p, its)
    }

    /// 把 AI 的拆分结果变成预览里的每一条
    func toParts(_ plan: SplitPlan, kind: TopicKind, items its: [TopicItem], convs: [Conv]) -> [TopicPart] {
        var out: [TopicPart] = []
        func conv(_ code: String?) -> String? {
            guard let code, code.hasPrefix("C"), let n = Int(code.dropFirst()), n >= 1, n <= convs.count else { return nil }
            return convs[n - 1].id
        }
        for p in plan.parts ?? [] {
            if kind == .conv {
                guard let n = p.to, n >= 1, n <= its.count, let t = p.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { continue }
                out.append(TopicPart(action: .reply, item: nil, conv: its[n - 1].conv?.id, text: t))
            } else {
                guard let n = p.item, n >= 1, n <= its.count else { continue }
                let it = its[n - 1]
                if p.action == "issue" {
                    let target = it.pending?.convId ?? conv(p.conv)
                    out.append(TopicPart(action: .issue, item: it.key, conv: target, text: (p.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                         unclear: target == nil))
                } else if !out.contains(where: { $0.action == .done && $0.item == it.key }) {
                    out.append(TopicPart(action: .done, item: it.key, conv: nil, text: ""))
                }
            }
        }
        for u in plan.unclear ?? [] {
            guard let t = u.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { continue }
            if kind == .conv {
                out.append(TopicPart(action: .reply, item: nil, conv: nil, text: t, unclear: true))
            } else {
                let g = u.guess.flatMap { $0 >= 1 && $0 <= its.count ? its[$0 - 1] : nil }
                out.append(TopicPart(action: .issue, item: g?.key, conv: g?.pending?.convId, text: t, unclear: true))
            }
        }
        return out
    }

    /// AI 没跑成时的兜底：待测卡片认「1、3 测完了」「2 有问题：…」；对话卡片整段当成一句拆不清的
    static func localSplit(_ text: String, kind: TopicKind, items its: [TopicItem]) -> [TopicPart] {
        guard kind == .test else { return [TopicPart(action: .reply, item: nil, conv: nil, text: text, unclear: true)] }
        var out: [TopicPart] = []
        var segs: [String] = [], cur = ""
        for ch in text { if "。；;\n".contains(ch) { segs.append(cur); cur = "" } else { cur.append(ch) } }
        segs.append(cur)
        for s in segs.map({ $0.trimmingCharacters(in: .whitespaces) }) where !s.isEmpty {
            let nums = s.matches(#"\d+"#).compactMap { Int($0) }.filter { $0 >= 1 && $0 <= its.count }
            let bad = s.range(of: "有问题|不对|报错|失败|不行|没生效|还是", options: .regularExpression) != nil
            let ok = s.range(of: "测完|通过|没问题|好了|OK|ok", options: .regularExpression) != nil
            let all = s.contains("都") || s.contains("全部")
            let targets = nums.isEmpty && all ? Array(1...max(1, its.count)) : nums
            if targets.isEmpty { out.append(TopicPart(action: .issue, item: nil, conv: nil, text: s, unclear: true)); continue }
            for n in targets {
                let it = its[n - 1]
                if bad { out.append(TopicPart(action: .issue, item: it.key, conv: it.pending?.convId, text: s, unclear: it.pending?.convId == nil)) }
                else if ok { out.append(TopicPart(action: .done, item: it.key, conv: nil, text: "")) }
                else { out.append(TopicPart(action: .issue, item: it.key, conv: it.pending?.convId, text: s, unclear: true)) }
            }
        }
        return out
    }

    // MARK: 卡片上的回复流程
    func draft(_ id: String) -> TopicDraft { drafts[id] ?? TopicDraft() }
    func setDraft(_ id: String, _ d: TopicDraft?) { drafts[id] = d }

    func split(_ cardId: String, text: String) async {
        guard let card = card(cardId) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        drafts[cardId] = TopicDraft(phase: .splitting, text: t)
        let convs = card.kind == .test ? issueCandidates(card) : []
        let sp = splitPrompt(card, text: t, convs: convs)
        let r = await ai(sp.prompt)
        var parts: [TopicPart] = []
        var note = ""
        switch r {
        case .success(let ans):
            if let d = Self.json(ans), let plan = try? JSONDecoder().decode(SplitPlan.self, from: d) {
                parts = toParts(plan, kind: card.kind, items: sp.items, convs: convs)
            } else { note = "本机 AI 的回答看不懂，先按简单规则拆了，请仔细核对" }
        case .failure(let e): note = "本机 AI 没跑成（\(e.msg)），先按简单规则拆了，请仔细核对"
        }
        if parts.isEmpty { parts = Self.localSplit(t, kind: card.kind, items: sp.items); if note.isEmpty { note = "AI 没拆出能发的内容，先按简单规则拆了，请核对" } }
        // 先把要发去的对话判断一下能不能回复
        for p in parts { if let id = p.conv, let c = convById(id) { await ReplyStore.shared.refresh(c) } }
        guard drafts[cardId]?.phase == .splitting else { return }   // 中途被取消
        drafts[cardId] = TopicDraft(phase: .preview, text: t, parts: parts, note: note)
    }

    func convById(_ id: String) -> Conv? { Store.shared.data.conversations.first { $0.id == id } }

    /// 预览里这一条为什么发不了；nil 表示能发
    func blockReason(_ p: TopicPart) -> String? {
        if p.action == .done { return p.item == nil ? "没选要勾掉哪一条" : nil }
        if p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "话是空的" }
        guard let id = p.conv else { return "还没选发给哪个对话" }
        guard let c = convById(id) else { return "这个对话找不到了" }
        guard let inf = ReplyStore.shared.info[c.id] else { return "正在判断能不能回复…" }
        if case .none(let why) = inf.route { return why.isEmpty ? "这个对话不能在桌宠里回复" : why }
        if ReplyStore.shared.isBusy(c.id) { return "这个对话正在回复中，等它回完" }
        if inf.running, case .lingee = inf.route {} else if inf.running { return "这个对话正在跑，等它停了再发" }
        return nil
    }

    /// 确认发出：同一个对话的几段合成一条发；待测的勾掉。返回发给了谁
    @discardableResult
    func confirm(_ cardId: String) -> [TopicSent] {
        guard var d = drafts[cardId], d.phase == .preview else { return [] }
        let parts = d.parts.filter { blockReason($0) == nil }
        guard !parts.isEmpty else { return [] }
        d.phase = .sending; drafts[cardId] = d
        var sent: [TopicSent] = []
        // 1. 勾掉测完的
        let doneKeys = parts.filter { $0.action == .done }.compactMap { $0.item }
        if !doneKeys.isEmpty {
            sent += Self.markTested(items(.test).filter { doneKeys.contains($0.key) })
        }
        // 2. 发给各对话（同一个对话合成一条）
        var order: [String] = [], texts: [String: [String]] = [:]
        for p in parts where p.action != .done {
            guard let id = p.conv else { continue }
            if texts[id] == nil { order.append(id) }
            texts[id, default: []].append(p.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        for id in order {
            guard let c = convById(id), let route = ReplyStore.shared.info[id]?.route else { continue }
            let t = texts[id]!.joined(separator: "\n")
            ReplyStore.shared.send(c, route: route, text: t)
            sent.append(TopicSent(to: c.title, text: t))
        }
        if let i = cache.cards.firstIndex(where: { $0.id == cardId }) {
            cache.cards[i].sent.insert(TopicSentBatch(at: Date(), list: sent), at: 0)
            cache.cards[i].sent = Array(cache.cards[i].sent.prefix(5))
            save()
        }
        drafts[cardId] = nil
        return sent
    }

    /// 勾掉测完的待测项：清单行改成 - [x] 挪到「已测完」，来自对话的标成已测完。主题卡片和「助手」的命令行都走这里
    static func markTested(_ its: [TopicItem]) -> [TopicSent] {
        guard !its.isEmpty else { return [] }
        let raws = its.compactMap { $0.pending?.convId == nil ? $0.pending?.raw : nil }
        let convIds = its.compactMap { $0.pending?.convId }
        let r = Checklist.markTested(raws)
        for id in convIds { Store.shared.setStage(id, .tested) }
        // 清单行勾掉了，同一个需求编号、还在「待测试」的对话也标成已测完，免得它又冒出来
        for c in Store.shared.data.conversations where c.stageValue == .test && !convIds.contains(c.id) {
            if let code = PendingStore.code(c.item), r.moved.contains(where: { $0.contains(code) }) { Store.shared.setStage(c.id, .tested) }
        }
        let okRaws = Set(r.moved)
        var sent: [TopicSent] = []
        for it in its {
            let ok = it.pending?.convId != nil || okRaws.contains(it.pending?.raw ?? "")
            sent.append(TopicSent(to: "勾掉", text: clip(it.title, 40), ok: ok))
        }
        PendingStore.shared.reload()
        return sent
    }

    // MARK: 真正调 kiro-cli（只读，和每晚整合一样）
    static let kiroAI: DigestAI = { prompt in
        guard let kiro = ActionProc.kiroPath() else { return .failure(AIError(msg: "本机没找到 kiro-cli")) }
        let cwd = (AI.root as NSString).appendingPathComponent("topics")
        try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        let args = ActionStore.shared.kiroArgs(tools: ["fs_read", "grep", "glob"], prompt: prompt)
        let o = await ActionProc.run(kiro, args, cwd: cwd, env: ActionProc.env(), timeout: 300)
        if o.timedOut { return .failure(AIError(msg: "超过 5 分钟没跑完，已停止")) }
        let p = ActionProc.parse(o.out)
        if let e = p.error, p.text.isEmpty { return .failure(AIError(msg: e)) }
        if p.text.isEmpty { return .failure(AIError(msg: "没有回答（退出码 \(o.code)）")) }
        return .success(p.text)
    }
}

extension String {
    func matches(_ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: self, range: NSRange(startIndex..., in: self)).compactMap { Range($0.range, in: self).map { String(self[$0]) } }
    }
}

// MARK: - 勾掉待测项：改成 - [x]，挪到「已测完」，写完成日期（和全局规则一样）

extension Checklist {
    /// 按原文找到这些行（连同下面缩进的补充行）挪走；改之前先备份。返回实际挪走的原文行
    @discardableResult
    static func markTested(_ raws: [String], now: Date = Date()) -> (moved: [String], msg: String) {
        guard !raws.isEmpty else { return ([], "") }
        guard let text = read() else { return ([], "清单文件读不到") }
        backup(now: now)
        var lines = split(text)
        guard let r = pendingRange(lines) else { return ([], "清单里找不到「待测试」段落") }
        let day = dayFmt.string(from: now)
        var take: [Int] = [], moved: [String] = [], block: [String] = []
        var used = Set<Int>()
        for raw in raws {
            guard let i = r.first(where: { !used.contains($0) && lines[$0] == raw }) else { continue }
            used.insert(i); take.append(i); moved.append(raw)
            var j = i + 1
            while j < r.upperBound, lines[j].hasPrefix("  "), !lines[j].hasPrefix(openMark) { used.insert(j); take.append(j); j += 1 }
            var body = String(raw.dropFirst(openMark.count))
            body = "- [x] " + body + "（\(day) 测完）"
            block.append(body)
            block += lines[(i + 1)..<j]
        }
        guard !moved.isEmpty else { return ([], "清单刚被改过，没对上原文，没勾") }
        lines = lines.enumerated().filter { !used.contains($0.offset) }.map { $0.element }
        if let h = lines.firstIndex(where: { $0.hasPrefix("## 已测完") }) {
            lines.insert(contentsOf: block, at: h + 1)
        } else {
            while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
            lines += ["", "## 已测完"] + block + [""]
        }
        guard atomicWrite(lines.joined(separator: "\n")) else { return ([], "写清单失败，没改") }
        return (moved, "")
    }

    static func backup(now: Date) {
        guard FileManager.default.fileExists(atPath: path) else { return }
        let dir = (Paths.home as NSString).appendingPathComponent("digest/backup")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        let dst = (dir as NSString).appendingPathComponent("待测试清单-" + f.string(from: now) + "-勾掉前.md")
        try? FileManager.default.removeItem(atPath: dst)
        try? FileManager.default.copyItem(atPath: path, toPath: dst)
    }
}
