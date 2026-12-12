import Foundation
import SwiftUI

// MARK: - 动作的「记忆」：每个参数填过什么、用了几次、最后一次什么时候；整组参数一起用过几次
// 存在 actions/.state/params/<动作id>.json（动作卡旁边的数据文件，不混进提示词，也不会被当成动作卡读）。

struct ParamValue: Codable, Hashable {
    var value: String
    var count: Int
    var last: Date
    /// 固化时从历史原话里提取的初始值
    var seeded: Bool? = nil
}

struct ParamRun: Codable, Hashable {
    var at: Date
    var values: [String: String]
}

struct ParamMemory: Codable {
    /// 参数名 → 填过的单个值
    var values: [String: [ParamValue]] = [:]
    /// 最近每次执行整组参数（用来找常用组合、上一次的值）
    var runs: [ParamRun] = []
    /// 主人点了「采用」固定下来的组合
    var pinned: [[String: String]] = []
}

/// 一个常用组合
struct ParamCombo: Identifiable, Hashable {
    var values: [String: String]
    var count: Int
    var last: Date
    var pinned: Bool
    var text: String
    var id: String { values.keys.sorted().map { "\($0)=\(values[$0] ?? "")" }.joined(separator: "&") }
}

/// AI 看了参数记录后给的建议：设默认值 / 合并成常用组合 / 补充常用值
struct ParamSuggestion: Codable, Identifiable, Hashable {
    var cardId: String
    /// default：把某参数设成默认值；combo：把几个参数固定成一个常用组合；seed：补充常用值
    var kind: String
    var reason: String
    var param: String? = nil
    var value: String? = nil
    var values: [String: String]? = nil
    var seeds: [String: [String]]? = nil
    var id: String { cardId + "|" + kind + "|" + (param ?? "") + (value ?? "") + (values?.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined() ?? "") + (seeds?.keys.sorted().joined() ?? "") }
}

extension ActionStore {
    private var paramsDir: String { (stateDir as NSString).appendingPathComponent("params") }
    private func paramsFile(_ id: String) -> String { (paramsDir as NSString).appendingPathComponent(id + ".json") }

    /// 逗号 / 换行分隔的值拆成单个，去空、去重、保持顺序
    static func splitValues(_ s: String) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for part in s.split(whereSeparator: { ",，\n".contains($0) }) {
            let t = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, seen.insert(t).inserted { out.append(t) }
        }
        return out
    }

    /// 这个参数是不是「多个值」：卡里写了 multi，或者说明里有「多个」「逗号」
    func isMulti(_ p: ActionParam) -> Bool {
        if let m = p.multi { return m }
        return p.label.contains("多个") || p.label.contains("逗号") || p.label.contains("，分隔")
    }

    /// 选项（choice）本来就有固定选项，不另外记常用值
    func remembers(_ p: ActionParam) -> Bool { p.kind != "choice" }

    func memory(_ c: ActionCard) -> ParamMemory {
        if let m = memCache[c.id] { return m }
        var m = ParamMemory()
        if let d = FileManager.default.contents(atPath: paramsFile(c.id)) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            if let x = try? dec.decode(ParamMemory.self, from: d) { m = x }
        }
        memCache[c.id] = m
        return m
    }

    func saveMemory(_ c: ActionCard, _ m: ParamMemory) {
        memCache[c.id] = m
        try? FileManager.default.createDirectory(atPath: paramsDir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? e.encode(m).write(to: URL(fileURLWithPath: paramsFile(c.id)))
        memoryTick += 1
    }

    /// 执行时记下：每个参数的每个值 +1，整组参数留一份
    func recordParams(_ c: ActionCard, _ v: [String: String]) {
        guard !c.params.isEmpty else { return }
        var m = memory(c)
        let now = Date()
        var kept: [String: String] = [:]
        for p in c.params {
            let raw = (v[p.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            kept[p.key] = raw
            guard remembers(p) else { continue }
            let items = isMulti(p) ? Self.splitValues(raw) : [raw]
            for it in items {
                var list = m.values[p.key] ?? []
                if let i = list.firstIndex(where: { $0.value == it }) { list[i].count += 1; list[i].last = now }
                else { list.append(ParamValue(value: it, count: 1, last: now)) }
                m.values[p.key] = list
            }
        }
        if !kept.isEmpty { m.runs.append(ParamRun(at: now, values: kept)); if m.runs.count > 40 { m.runs.removeFirst(m.runs.count - 40) } }
        saveMemory(c, m)
    }

    /// 排序：用得多、用得近。分数 = 次数 × 0.5^(距今天数/14)，同分近的在前
    func ranked(_ c: ActionCard, _ key: String, now: Date = Date()) -> [ParamValue] {
        let list = memory(c).values[key] ?? []
        func score(_ x: ParamValue) -> Double { Double(x.count) * pow(0.5, max(0, now.timeIntervalSince(x.last)) / 86400 / 14) }
        return list.sorted { score($0) != score($1) ? score($0) > score($1) : $0.last > $1.last }
    }

    func removeValue(_ c: ActionCard, key: String, value: String) {
        var m = memory(c)
        m.values[key]?.removeAll { $0.value == value }
        saveMemory(c, m)
    }

    /// 固化或采纳「补充常用值」时：写成初始值。越靠前越常用（排在前面的时间稍新）
    func seed(_ c: ActionCard, _ seeds: [String: [String]]) {
        var m = memory(c)
        let base = Date().addingTimeInterval(-3600 * 24 * 7)   // 初始值当作一周前用过一次，真用过的会很快排到前面
        for p in c.params where remembers(p) {
            var items: [String] = []
            for s in seeds[p.key] ?? [] { items += isMulti(p) || s.contains(",") || s.contains("，") ? Self.splitValues(s) : [s.trimmingCharacters(in: .whitespacesAndNewlines)] }
            var list = m.values[p.key] ?? []
            for (i, it) in items.filter({ !$0.isEmpty }).prefix(8).enumerated() where !list.contains(where: { $0.value == it }) {
                list.append(ParamValue(value: it, count: 1, last: base.addingTimeInterval(-Double(i)), seeded: true))
            }
            if !list.isEmpty { m.values[p.key] = list }
        }
        saveMemory(c, m)
    }

    /// 打开表单时的默认值：剪贴板类取剪贴板；设了默认值的用默认值；否则用上一次填的
    func initialValues(_ c: ActionCard) -> [String: String] {
        let last = memory(c).runs.last?.values ?? [:]
        var v: [String: String] = [:]
        for p in c.params {
            if p.kind == "clipboard" { v[p.key] = NSPasteboard.general.string(forType: .string) ?? (p.defaultValue ?? "") }
            else if let d = p.defaultValue, !d.isEmpty { v[p.key] = d }
            else if let l = last[p.key] { v[p.key] = l }
            else if p.kind == "choice" { v[p.key] = p.options?.first ?? "" }
            else { v[p.key] = "" }
        }
        return v
    }

    // MARK: 常用组合

    /// 组合里不放剪贴板类的参数（每次内容都不同）；多值参数排序后比较，所以顺序不同算同一组
    private func comboKey(_ c: ActionCard, _ v: [String: String]) -> [String: String] {
        var k: [String: String] = [:]
        for p in c.params where p.kind != "clipboard" {
            let raw = (v[p.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            k[p.key] = isMulti(p) ? Self.splitValues(raw).sorted().joined(separator: ", ") : raw
        }
        return k
    }

    /// 同一组参数用过两次以上，或主人采用过的，就是常用组合；至少两个参数才算组合
    func combos(_ c: ActionCard) -> [ParamCombo] {
        let m = memory(c)
        var tally: [String: (v: [String: String], n: Int, last: Date)] = [:]
        for r in m.runs {
            let k = comboKey(c, r.values)
            guard k.count >= 2 else { continue }
            let id = ParamCombo(values: k, count: 0, last: r.at, pinned: false, text: "").id
            if var t = tally[id] { t.n += 1; t.last = max(t.last, r.at); tally[id] = t } else { tally[id] = (k, 1, r.at) }
        }
        var out: [ParamCombo] = tally.values.filter { $0.n >= 2 }.map { ParamCombo(values: $0.v, count: $0.n, last: $0.last, pinned: false, text: comboText(c, $0.v)) }
        for pv in m.pinned {
            let k = comboKey(c, pv)
            guard k.count >= 2 else { continue }
            let probe = ParamCombo(values: k, count: 0, last: .distantPast, pinned: true, text: "")
            if let i = out.firstIndex(where: { $0.id == probe.id }) { out[i].pinned = true }
            else { out.append(ParamCombo(values: k, count: 0, last: .distantPast, pinned: true, text: comboText(c, k))) }
        }
        return out.sorted { ($0.count, $0.last) > ($1.count, $1.last) }
    }

    /// 简短的话描述一组参数，如「demo-web、demo-build · feature_sit · 3 天」
    func comboText(_ c: ActionCard, _ v: [String: String]) -> String {
        var parts: [String] = []
        for p in c.params {
            guard let raw = v[p.key], !raw.isEmpty else { continue }
            if isMulti(p) { parts.append(Self.splitValues(raw).map { Self.shortValue($0, 14) }.joined(separator: "、")); continue }
            if raw.allSatisfy({ $0.isNumber }), let u = ["小时", "天", "周", "个", "条"].first(where: { p.label.contains($0) }) { parts.append("\(raw) \(u)"); continue }
            parts.append(Self.shortValue(raw, 14))
        }
        return parts.joined(separator: " · ")
    }

    /// 选项上显示的短文字：路径显示文件夹名，长内容显示开头一截
    static func shortValue(_ s: String, _ n: Int = 18) -> String {
        if s.hasPrefix("/") || s.hasPrefix("~") {
            let name = (s as NSString).lastPathComponent
            if !name.isEmpty { return name }
        }
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    // MARK: 建议（采用才生效）

    func adopt(_ s: ParamSuggestion) {
        guard let c = cards.first(where: { $0.id == s.cardId }) else { paramSuggestions.removeAll { $0.id == s.id }; saveCandidates(); return }
        switch s.kind {
        case "default":
            if let k = s.param, let v = s.value, let i = c.params.firstIndex(where: { $0.key == k }) {
                var nc = c; nc.params[i].defaultValue = v; save(nc)
            }
        case "combo":
            if let v = s.values { var m = memory(c); m.pinned.append(v); saveMemory(c, m) }
        case "seed":
            if let sd = s.seeds { seed(c, sd) }
        default: break
        }
        paramSuggestions.removeAll { $0.id == s.id }; saveCandidates()
    }
    func dismiss(_ s: ParamSuggestion) { paramSuggestions.removeAll { $0.id == s.id }; saveCandidates() }

    /// AI 给的建议先过一遍：动作和参数要真存在，默认值要是真填过的
    func validSuggestion(_ s: ParamSuggestion) -> ParamSuggestion? {
        guard let c = cards.first(where: { $0.id == s.cardId }) else { return nil }
        let keys = Set(c.params.map { $0.key })
        switch s.kind {
        case "default":
            guard let k = s.param, let v = s.value, keys.contains(k), !v.isEmpty else { return nil }
            if c.params.first(where: { $0.key == k })?.defaultValue == v { return nil }
            return s
        case "combo":
            guard let v = s.values, v.count >= 2, v.keys.allSatisfy({ keys.contains($0) }) else { return nil }
            return s
        case "seed":
            guard var sd = s.seeds else { return nil }
            sd = sd.filter { keys.contains($0.key) }
            let have = memory(c).values
            sd = sd.mapValues { $0.filter { x in !x.isEmpty && !(have.values.joined().contains { $0.value == x }) } }.filter { !$0.value.isEmpty }
            guard !sd.isEmpty else { return nil }
            var n = s; n.seeds = sd; return n
        default: return nil
        }
    }
}

// MARK: - 自动换行的选项排布

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.init(width: w, height: nil))
            if x > 0, x + sz.width > w { y += rowH + spacing; x = 0; rowH = 0 }
            x += sz.width + spacing; rowH = max(rowH, sz.height); maxW = max(maxW, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.init(width: bounds.width, height: nil))
            if x > bounds.minX, x + sz.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .init(width: min(sz.width, bounds.width), height: sz.height))
            x += sz.width + spacing; rowH = max(rowH, sz.height)
        }
    }
}
