import Foundation

// MARK: - 记忆：桌宠自己的长期记忆（取代原来的问题库）
// 存在数据文件里（和备忘、对话登记同一个文件、同一把锁），命令行 worktrack mem-* 和桌宠里的写法一样：
//   - 每条记忆属于一个分组（按主题，宁粗勿细，同类归一组，对不上才新建，不建「待归类」）；
//   - 写之前先找有没有相近的旧记忆：有就让写的人改那一条（补充、补场景），不新增重复条目；
//   - 每次改动记一笔，能撤销（助手聊天里的「已记住」和每周记忆整合的合并都靠它撤销）。
// 分组可以设成「每次都带上」（比如「偏好和规则」）：助手页签的总管和每个 bot 开会话时带上这些；其余的按需用 memory 命令查。

struct Memory: Codable, Identifiable, Hashable {
    var id: String
    var group: String
    /// 内容（可多行）
    var text: String
    /// 适用场景：这条在什么情况下成立（例外、特殊情况写在这里，不覆盖常规做法）
    var scene: String? = nil
    /// 出处：哪个对话、哪个 bot、问题库迁移……
    var from: String? = nil
    var createdAt: String?
    var updatedAt: String? = nil
}

struct MemGroup: Codable, Hashable {
    var name: String
    var desc: String? = nil
    var aliases: [String]? = nil
    /// 每次开会话都带上（偏好和规则这类常驻记忆）
    var always: Bool? = nil
    var createdAt: String? = nil
}

/// 一次改动：改之前那几条的样子 + 改完后涉及的编号。撤销 = 去掉 after 里的、放回 before 里的
struct MemLog: Codable, Hashable, Identifiable {
    var id: String
    var at: String
    /// add / update / delete / merge
    var kind: String
    /// 给人看的一句话
    var text: String
    var before: [Memory] = []
    var after: [String] = []
    var undone: Bool? = nil
}

struct MemError: Error { var message: String; var near: [Memory] = [] }

enum MemText {
    /// 忽略大小写、空格、标点（和命令行一致）
    static func norm(_ s: String) -> String { normWorkName(s) }
    static func bigrams(_ n: String) -> Set<String> {
        let c = Array(n)
        guard c.count >= 2 else { return [n] }
        return Set((0..<(c.count - 1)).map { String(c[$0...$0 + 1]) })
    }
    static func dice(_ a: String, _ b: String) -> Double {
        let x = bigrams(a), y = bigrams(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return 2 * Double(x.intersection(y).count) / Double(x.count + y.count)
    }
    /// 两条记忆像不像（同一件事）：短的那条整个包含在长的里，或者字面重合度高
    static func sameThing(_ a: String, _ b: String) -> Bool {
        let x = norm(a), y = norm(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if min(x.count, y.count) >= 8 && (x.contains(y) || y.contains(x)) { return true }
        let p = unitBigrams(a), q = unitBigrams(b)
        guard !p.isEmpty, !q.isEmpty else { return false }
        return 2 * Double(p.intersection(q).count) / Double(p.count + q.count) >= dupLimit
    }
    /// 英文单词、数字整个算一个单位，汉字一个字一个单位，再两两相连（和命令行一致）
    static func unitBigrams(_ s: String) -> Set<String> {
        var u: [String] = [], cur = ""
        for ch in s.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { cur.append(ch); continue }
            if !cur.isEmpty { u.append(cur); cur = "" }
            if ch.isLetter { u.append(String(ch)) }
        }
        if !cur.isEmpty { u.append(cur) }
        guard u.count >= 2 else { return Set(u) }
        return Set((0..<(u.count - 1)).map { u[$0] + "|" + u[$0 + 1] })
    }
    static let dupLimit = 0.55
    /// 英文单词（至少 3 个字母）
    static func tokens(_ s: String) -> Set<String> {
        let stop: Set<String> = ["app", "the", "and", "for", "bug", "api", "dev", "test"]
        var out = Set<String>(), cur = ""
        for ch in s.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { cur.append(ch) } else { if cur.count >= 3 && !stop.contains(cur) { out.insert(cur) }; cur = "" }
        }
        if cur.count >= 3 && !stop.contains(cur) { out.insert(cur) }
        return out
    }
    /// 新分组名和已有分组太像（和对话跟进的分组判断一样）：返回原因
    static func groupClash(_ name: String, _ g: MemGroup) -> String? {
        let n = norm(name)
        for label in [g.name] + (g.aliases ?? []) {
            let m = norm(label)
            guard !n.isEmpty, !m.isEmpty else { continue }
            if min(n.count, m.count) >= 2 && (n.contains(m) || m.contains(n)) { return "和「\(label)」重叠" }
            if let t = tokens(name).intersection(tokens(label)).sorted().first { return "都有「\(t)」" }
            if dice(n, m) >= 0.45 { return "和「\(label)」字面相近" }
        }
        return nil
    }
    /// 这些名字不当分组（要按主题归，不建杂物筐）
    static let junk = ["待归类", "未分类", "其他", "其它", "杂项", "默认", "临时", "misc", "other"]
    static func isJunk(_ name: String) -> Bool { junk.contains { norm($0) == norm(name) } }
}

// MARK: - 读写（都走 Store.mutate：同一把锁、原子写回）

extension Store {
    var memories: [Memory] { data.memories ?? [] }
    /// 分组：登记过的 + 记忆里出现了但没登记的
    var memGroups: [MemGroup] { Self.memGroups(data) }
    nonisolated static func memGroups(_ d: DataFile) -> [MemGroup] {
        var l = d.memGroups ?? []
        for m in d.memories ?? [] where !l.contains(where: { $0.name == m.group }) { l.append(MemGroup(name: m.group)) }
        return l
    }
    func memCount(_ g: String) -> Int { memories.filter { $0.group == g }.count }
    var memLog: [MemLog] { data.memLog ?? [] }

    nonisolated static func findGroup(_ d: DataFile, _ name: String) -> MemGroup? {
        let n = MemText.norm(name)
        guard !n.isEmpty else { return nil }
        return memGroups(d).first { MemText.norm($0.name) == n || ($0.aliases ?? []).contains { MemText.norm($0) == n } }
    }

    nonisolated static func newId() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased() }

    /// 相近的旧记忆（写之前查重用）
    nonisolated static func similar(_ d: DataFile, _ text: String, except: String? = nil) -> [Memory] {
        (d.memories ?? []).filter { $0.id != except && MemText.sameThing($0.text, text) }
    }

    private nonisolated static func log(_ d: inout DataFile, _ kind: String, _ text: String, before: [Memory], after: [String]) -> String {
        var l = d.memLog ?? []
        let e = MemLog(id: newId(), at: nowString(), kind: kind, text: text, before: before, after: after)
        l.insert(e, at: 0)
        d.memLog = Array(l.prefix(200))
        return e.id
    }
    nonisolated static func brief(_ s: String, _ n: Int = 60) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 落到正式的分组名上：名字或别名一致就用那一组；newGroup 时新建（太像已有的会被拒）
    nonisolated static func resolveGroup(_ d: inout DataFile, _ name: String, newGroup: Bool, desc: String?) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MemError(message: "缺少分组") }
        if let g = findGroup(d, name) { return g.name }
        let list = memGroups(d).map { "「\($0.name)」" + (($0.desc ?? "").isEmpty ? "" : "（\($0.desc!)）") }.joined(separator: "、")
        guard newGroup else {
            throw MemError(message: "没有叫「\(name)」的记忆分组。按内容的主题改用已有分组：\(list.isEmpty ? "（还没有分组）" : list)；确实都不合适再加 --new-group --desc <这组记什么> 新建")
        }
        if MemText.isJunk(name) { throw MemError(message: "不建「\(name)」这种杂物分组：按内容的主题归到已有分组，或起一个说明主题的名字") }
        for g in memGroups(d) {
            if let why = MemText.groupClash(name, g) { throw MemError(message: "「\(name)」和已有分组「\(g.name)」太像了（\(why)），同类内容归一组，改用「\(g.name)」") }
        }
        let ds = (desc ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ds.isEmpty else { throw MemError(message: "新建分组要同时给 --desc（这组记什么，一句话）") }
        var l = d.memGroups ?? []
        l.append(MemGroup(name: name, desc: ds, aliases: [], createdAt: nowString()))
        d.memGroups = l
        return name
    }

    /// 记一条。有相近的旧记忆时不新增，报出那几条让写的人去改（force = 确实是另一件事）
    @discardableResult
    func addMemory(group: String, text: String, scene: String? = nil, from: String? = nil,
                   newGroup: Bool = false, desc: String? = nil, force: Bool = false) throws -> (memory: Memory, log: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw MemError(message: "内容是空的") }
        var err: MemError?
        var out: (Memory, String)?
        mutate { d in
            do {
                if !force {
                    let near = Self.similar(d, t)
                    if !near.isEmpty {
                        throw MemError(message: "已经有相近的记忆，没有新增。请改那一条（补充内容或补适用场景）：" +
                                       near.prefix(3).map { "[\($0.id)]（\($0.group)）\(Self.brief($0.text, 80))" }.joined(separator: "；") +
                                       "。确实是另一件事再加 --force", near: near)
                    }
                }
                var probe = d
                let g = try Self.resolveGroup(&probe, group, newGroup: newGroup, desc: desc)
                d = probe
                let sc = scene?.trimmingCharacters(in: .whitespacesAndNewlines)
                let m = Memory(id: Self.newId(), group: g, text: t, scene: (sc?.isEmpty ?? true) ? nil : sc, from: from, createdAt: nowString())
                var l = d.memories ?? []
                l.insert(m, at: 0)
                d.memories = l
                out = (m, Self.log(&d, "add", "已记住：" + Self.brief(t), before: [], after: [m.id]))
            } catch let e as MemError { err = e } catch {}
        }
        if let err { throw err }
        guard let out else { throw MemError(message: "没存上") }
        return (out.0, out.1)
    }

    /// 改一条：给了才改（scene 给空字符串 = 去掉场景）
    @discardableResult
    func updateMemory(_ id: String, text: String? = nil, scene: String? = nil, group: String? = nil,
                      newGroup: Bool = false, desc: String? = nil, quiet: Bool = false) throws -> (memory: Memory, log: String?) {
        var err: MemError?
        var out: (Memory, String?)?
        mutate { d in
            do {
                guard var l = d.memories, let i = l.firstIndex(where: { $0.id == id }) else { throw MemError(message: "没找到记忆 \(id)") }
                let before = l[i]
                if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    guard !t.isEmpty else { throw MemError(message: "内容不能改成空的；要去掉这条用删除") }
                    l[i].text = t
                }
                if let s = scene?.trimmingCharacters(in: .whitespacesAndNewlines) { l[i].scene = s.isEmpty ? nil : s }
                if let g = group {
                    var probe = d
                    l[i].group = try Self.resolveGroup(&probe, g, newGroup: newGroup, desc: desc)
                    d.memGroups = probe.memGroups
                }
                guard l[i] != before else { out = (before, nil); return }
                l[i].updatedAt = nowString()
                d.memories = l
                // 界面上边打字边保存的那种不记撤销（自己改的自己看得见）
                let lg = quiet ? nil : Self.log(&d, "update", "已更新记忆：" + Self.brief(l[i].text), before: [before], after: [id])
                out = (l[i], lg)
            } catch let e as MemError { err = e } catch {}
        }
        if let err { throw err }
        guard let out else { throw MemError(message: "没改成") }
        return (out.0, out.1)
    }

    @discardableResult
    func deleteMemory(_ id: String) throws -> (memory: Memory, log: String) {
        var out: (Memory, String)?
        mutate { d in
            guard let m = d.memories?.first(where: { $0.id == id }) else { return }
            d.memories?.removeAll { $0.id == id }
            out = (m, Self.log(&d, "delete", "已删除记忆：" + Self.brief(m.text), before: [m], after: []))
        }
        guard let out else { throw MemError(message: "没找到记忆 \(id)") }
        return out
    }

    /// 几条合成一条（每晚整合用）：返回撤销编号
    @discardableResult
    func mergeMemories(_ ids: [String], group: String, text: String, scene: String?, from: String, note: String) -> String? {
        var out: String?
        mutate { d in
            let olds = (d.memories ?? []).filter { ids.contains($0.id) }
            guard !olds.isEmpty else { return }
            let g = Self.findGroup(d, group)?.name ?? olds[0].group
            let sc = scene?.trimmingCharacters(in: .whitespacesAndNewlines)
            let first = olds.compactMap { $0.createdAt }.min()
            let m = Memory(id: Self.newId(), group: g, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                           scene: (sc?.isEmpty ?? true) ? nil : sc, from: from, createdAt: first ?? nowString(), updatedAt: nowString())
            var l = d.memories ?? []
            let at = l.firstIndex { ids.contains($0.id) } ?? 0
            l.removeAll { ids.contains($0.id) }
            l.insert(m, at: min(at, l.count))
            d.memories = l
            out = Self.log(&d, "merge", note, before: olds, after: [m.id])
        }
        return out
    }

    /// 撤销一次改动。返回说明
    @discardableResult
    func undoMemory(_ logId: String) -> String {
        var msg = "没找到这次改动"
        mutate { d in
            guard var logs = d.memLog, let i = logs.firstIndex(where: { $0.id == logId }) else { return }
            if logs[i].undone == true { msg = "已经撤销过了"; return }
            let e = logs[i]
            var l = d.memories ?? []
            let drop = Set(e.after + e.before.map(\.id))
            let at = l.firstIndex { drop.contains($0.id) } ?? 0
            l.removeAll { drop.contains($0.id) }
            l.insert(contentsOf: e.before, at: min(at, l.count))
            d.memories = l
            for g in Set(e.before.map(\.group)) where !Self.memGroups(d).contains(where: { $0.name == g }) {
                d.memGroups = (d.memGroups ?? []) + [MemGroup(name: g, createdAt: nowString())]
            }
            logs[i].undone = true
            d.memLog = logs
            msg = "已撤销"
        }
        return msg
    }
    func memLogEntry(_ id: String) -> MemLog? { memLog.first { $0.id == id } }

    // MARK: 分组
    /// 改名；新名字已经是另一个分组时就是合并，旧名字记成别名
    func renameMemGroup(_ old: String, to new: String) {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty, new != old else { return }
        mutate { d in
            var gs = Self.memGroups(d)
            let target = gs.first { MemText.norm($0.name) == MemText.norm(new) && $0.name != old }
            if let t = target, let ti = gs.firstIndex(of: t) {
                var al = gs[ti].aliases ?? []
                if let o = gs.first(where: { $0.name == old }) {
                    for a in [o.name] + (o.aliases ?? []) where !al.contains(where: { MemText.norm($0) == MemText.norm(a) }) { al.append(a) }
                    if (gs[ti].desc ?? "").isEmpty { gs[ti].desc = o.desc }
                    if o.always == true { gs[ti].always = true }
                }
                gs[ti].aliases = al
                gs.removeAll { $0.name == old }
                for k in (d.memories ?? []).indices where d.memories![k].group == old { d.memories![k].group = t.name }
            } else if let oi = gs.firstIndex(where: { $0.name == old }) {
                gs[oi].name = new
                var al = gs[oi].aliases ?? []
                if !al.contains(old) { al.append(old) }
                gs[oi].aliases = al
                for k in (d.memories ?? []).indices where d.memories![k].group == old { d.memories![k].group = new }
            }
            d.memGroups = gs
        }
    }
    func setMemGroupAlways(_ name: String, _ on: Bool) {
        mutate { d in
            var gs = Self.memGroups(d)
            if let i = gs.firstIndex(where: { $0.name == name }) { gs[i].always = on ? true : nil }
            d.memGroups = gs
        }
    }
    func setMemGroupDesc(_ name: String, _ desc: String) {
        mutate { d in
            var gs = Self.memGroups(d)
            let t = desc.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = gs.firstIndex(where: { $0.name == name }) { gs[i].desc = t.isEmpty ? nil : t }
            d.memGroups = gs
        }
    }
    /// 界面上新建一个分组（只要名字）
    func addMemGroup(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        if let g = Self.findGroup(data, n) { return g.name }
        mutate { d in d.memGroups = Self.memGroups(d) + [MemGroup(name: n, aliases: [], createdAt: nowString())] }
        return n
    }
    /// 空分组删掉
    func dropMemGroup(_ name: String) {
        guard memCount(name) == 0 else { return }
        mutate { d in d.memGroups = Self.memGroups(d).filter { $0.name != name } }
    }

    // MARK: 查
    /// 按关键词查：内容、场景、分组里含有几个词就算几分，分高的在前
    nonisolated static func searchMemories(_ list: [Memory], _ q: String) -> [Memory] {
        let words = q.lowercased().split(whereSeparator: { " 　,，、".contains($0) }).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return list }
        return list.compactMap { m -> (Int, Memory)? in
            let t = (m.group + " " + m.text + " " + (m.scene ?? "")).lowercased()
            let n = words.filter { t.contains($0) }.count
            return n > 0 ? (n, m) : nil
        }.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

// MARK: - 给 AI 的那一段

enum MemoryPrompt {
    /// 常驻记忆的建议上限：超了不截断，靠每周一次的记忆整合（随每晚整合跑，距上次满 7 天才做）合并压缩
    static let residentLimit = 30

    static func resident(_ d: DataFile) -> [Memory] {
        let gs = Set(Store.memGroups(d).filter { $0.always == true }.map(\.name))
        return (d.memories ?? []).filter { gs.contains($0.group) }
    }
    static func line(_ m: Memory) -> String {
        "- " + m.text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "\n  ")
            + ((m.scene ?? "").isEmpty ? "" : "（适用：\(m.scene!)）")
    }
    static func residentBlock(_ d: DataFile) -> String {
        let l = resident(d)
        guard !l.isEmpty else { return "（还没有）" }
        return l.map(line).joined(separator: "\n")
    }
    static func groupNames(_ d: DataFile) -> String {
        Store.memGroups(d).map(\.name).joined(separator: "、")
    }

    /// 总管：常驻记忆 + 什么时候把「记住」交给记忆 bot
    static func boss(_ d: DataFile) -> String {
        """


        ## 主人的偏好和规则（常驻记忆）

        下面是主人让桌宠一直记着的，分派任务、汇报时照着做；交给 bot 的任务和这些有关时，把相关的那条写进 task：
        \(residentBlock(d))

        其余记忆按主题分组（\(groupNames(d).isEmpty ? "还没有" : groupNames(d))），不在这里；要查就交给记忆 bot（memory）。

        ## 什么时候记

        只有这三种情况，才额外分一个任务给记忆 bot（memory）去记，其余不记：
        1. 主人明确说「记住」「以后都……」「记一下这个习惯」；
        2. 主人纠正了你或 bot 的做法（「不对，应该……」「不是这样」）；
        3. 同一种做法在之前的对话里反复出现（不是第一次）。
        交给记忆 bot 的 task 里写清：要记的内容、主人的原话、这次是不是有特殊原因（一次性的例外要写明原因，记忆 bot 会判断是改常规做法还是只补一个场景）。
        「记一下 XX」这种随手记的事是备忘（note），不是记忆；分不清时，是「以后都这样做」的规则、偏好、经验归记忆，一件待办或一条信息归备忘。
        """
    }

    /// bot：常驻记忆 + 要查别的记忆时怎么办
    static func helper(_ d: DataFile, caps: [String]) -> String {
        let how = caps.contains("memory")
            ? "要查别的记忆，用你能力里的 memory search。"
            : "要查别的记忆、或主人在任务里让你记住什么，叫记忆 bot（memory）。"
        return """
        # 主人的偏好和规则（常驻记忆）

        做事时照着下面这些做（括号里是适用场景，不在那个场景时按常规做法）：
        \(residentBlock(d))

        其余记忆按主题分组放着，没全带给你。\(how)


        """
    }
}
