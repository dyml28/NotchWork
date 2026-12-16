import Foundation

// MARK: - 客户端「助手」页：维护总管和所有 bot 的说明文件
// 文件放在 assistant/helpers/：
//   - <键>.md：一个 bot。桌宠自带的（文件头 builtin: true）每次 install.sh 都会更新；其余是主人自己建的（自定义）。
//   - coordinator.md：总管。
//   - overrides/<键>.md：主人改过的内置 bot / 总管。读的时候优先用它，install.sh 不碰这个文件夹，所以重装不会盖掉主人的修改。
//     「恢复默认」就是删掉这份覆盖文件，回到内置那份。
// 自定义 bot 直接改它自己的文件；能改名（显示的名字）、能改文件名（键）、能删。内置 bot 和总管不能删。

/// 一份 bot 说明拆开后的样子（正文保留原文，不替换 {{CLI}}）
struct BotDoc: Equatable {
    var key: String
    var name: String
    var brief: String
    var caps: [String]
    var builtin: Bool
    var body: String

    static func from(key: String, text t: String) -> BotDoc {
        var meta: [String: String] = [:]
        var body = t
        let lines = t.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for l in lines[1..<end] {
                guard let c = l.firstIndex(of: ":") else { continue }
                let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                meta[k] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
            body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        // 名字、职责、能力的认法和 AssistFiles.parse 一样（含没有文件头的旧格式）
        let s = AssistFiles.parse(key: key, text: t)
        return BotDoc(key: key, name: s.name, brief: s.brief, caps: s.caps,
                      builtin: ["true", "yes", "1", "是"].contains((meta["builtin"] ?? "").lowercased()), body: body)
    }

    var text: String {
        func one(_ s: String) -> String { s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        var h = "---\nname: \(one(name))\nbrief: \(one(brief))\ncaps: \(caps.joined(separator: ", "))\n"
        if builtin { h += "builtin: true\n" }
        return h + "---\n" + body.trimmingCharacters(in: .newlines) + "\n"
    }
}

enum BotAdmin {
    static let coordinatorKey = "coordinator"
    static var overrides: String { (AssistFiles.helpers as NSString).appendingPathComponent("overrides") }
    static func basePath(_ key: String) -> String { (AssistFiles.helpers as NSString).appendingPathComponent(key + ".md") }
    static func overridePath(_ key: String) -> String { (overrides as NSString).appendingPathComponent(key + ".md") }

    /// 实际用的那份：内置 bot / 总管有覆盖文件就用覆盖文件
    static func effectivePath(_ key: String) -> String {
        let o = overridePath(key)
        if FileManager.default.fileExists(atPath: o), FileManager.default.fileExists(atPath: basePath(key)) { return o }
        return basePath(key)
    }
    static func isModified(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: overridePath(key)) && FileManager.default.fileExists(atPath: basePath(key))
    }

    /// 能力（notchctl 的命令组）在页面上的说法
    static let capLabels: [String: String] = [
        "todo": "AI 待办（看、回答 AI 等我回答的问题）",
        "note": "备忘（列出、搜索、新建、修改、删除）",
        "conv": "对话跟进和待测（列出、回复、标结束、标测完）",
        "run": "进行中（正在跑的 AI 会话：看、发消息、停止）",
        "action": "动作（列出、运行、看结果、新建）",
    ]

    enum Kind: Equatable { case coordinator, builtin, custom }
    struct Entry: Identifiable, Equatable {
        var key: String
        var name: String
        var kind: Kind
        /// 读不出来 / 文件名不合法时的原因（有原因的不能编辑）
        var error: String? = nil
        var file: String
        var id: String { key }
    }

    enum Failure: Error, Equatable { case reason(String) }
    static func reason(_ e: Error) -> String {
        if case Failure.reason(let s)? = e as? Failure { return s }
        return e.localizedDescription
    }

    static func read(_ path: String) throws -> String {
        guard let d = FileManager.default.contents(atPath: path) else {
            throw Failure.reason(FileManager.default.fileExists(atPath: path) ? "说明文件读不出来（没有读的权限）" : "说明文件不见了（可能被删了）")
        }
        guard let t = String(data: d, encoding: .utf8) else { throw Failure.reason("说明文件读不出来（不是 UTF-8 文本），用文本编辑器另存为 UTF-8 再来") }
        return t
    }

    /// 左边列表：总管在最上面，下面是所有 bot（内置在前），读不出来、文件名不合法的也列出来并写原因
    static func entries() -> [Entry] {
        var out: [Entry] = []
        let cp = effectivePath(coordinatorKey)
        var ce = Entry(key: coordinatorKey, name: "总管", kind: .coordinator, file: cp)
        if !FileManager.default.fileExists(atPath: basePath(coordinatorKey)) { ce.error = "缺少总管说明文件 coordinator.md，重新跑一次 install.sh" }
        else { do { _ = try read(cp) } catch { ce.error = reason(error) } }
        out.append(ce)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: AssistFiles.helpers)) ?? [])
            .filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") && !$0.hasPrefix("_") && $0 != coordinatorKey + ".md" }
        var bots: [Entry] = []
        for f in files {
            let key = String(f.dropLast(3))
            let p = effectivePath(key)
            guard AssistFiles.validKey(key) else {
                bots.append(Entry(key: key, name: f, kind: .custom, error: "文件名「\(f)」不合法：只能用字母、数字、- 和 _，这个 bot 不会被用到。到文件夹里改个名就好", file: p))
                continue
            }
            do {
                let d = BotDoc.from(key: key, text: try read(p))
                let base = (try? read(basePath(key))).map { BotDoc.from(key: key, text: $0).builtin } ?? d.builtin
                bots.append(Entry(key: key, name: d.name, kind: base ? .builtin : .custom, file: p))
            } catch {
                bots.append(Entry(key: key, name: key, kind: .custom, error: reason(error), file: p))
            }
        }
        bots.sort { a, b in
            let ia = a.kind == .builtin ? (AssistFiles.builtinOrder.firstIndex(of: a.key) ?? 50) : 100
            let ib = b.kind == .builtin ? (AssistFiles.builtinOrder.firstIndex(of: b.key) ?? 50) : 100
            return ia != ib ? ia < ib : a.key < b.key
        }
        return out + bots
    }

    static func isBuiltin(_ key: String) -> Bool {
        guard let t = try? read(basePath(key)) else { return false }
        return BotDoc.from(key: key, text: t).builtin
    }

    // MARK: 读写

    static func doc(_ key: String) throws -> BotDoc { BotDoc.from(key: key, text: try read(effectivePath(key))) }
    static func coordinatorText() throws -> String { try read(effectivePath(coordinatorKey)) }

    /// 写一份：内置 bot 和总管写覆盖文件（和内置的一模一样时删掉覆盖文件），自定义 bot 写它自己的文件
    private static func write(_ key: String, _ text: String) throws {
        let fm = FileManager.default
        if key == coordinatorKey || isBuiltin(key) {
            if let base = try? read(basePath(key)), base == text {
                try? fm.removeItem(atPath: overridePath(key)); return
            }
            try fm.createDirectory(atPath: overrides, withIntermediateDirectories: true)
            try text.write(toFile: overridePath(key), atomically: true, encoding: .utf8)
        } else {
            guard fm.fileExists(atPath: basePath(key)) else { throw Failure.reason("说明文件不见了（可能被删了）") }
            try text.write(toFile: basePath(key), atomically: true, encoding: .utf8)
        }
    }

    /// 存一个 bot。名字不合法时返回原因、不存（别的字段照存，名字用文件里原来的）
    @discardableResult
    static func save(_ d: BotDoc) throws -> String? {
        var d = d
        let old = try doc(d.key)
        d.builtin = old.builtin     // 内置不内置不由页面改
        d.caps = AssistFiles.groups.filter { d.caps.contains($0) }
        let why = checkName(d.name, except: d.key)
        if why != nil { d.name = old.name }
        if old.text != d.text || (try? read(effectivePath(d.key))) != d.text { try write(d.key, d.text) }
        return why
    }

    static func saveCoordinator(_ text: String) throws { try write(coordinatorKey, text) }

    /// 名字能不能用：nil = 可以
    static func checkName(_ n: String, except: String? = nil) -> String? {
        let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "名字不能空着" }
        if t.count > 24 { return "名字太长了，最多 24 个字" }
        if t.contains("\n") || t.contains("\r") { return "名字里不能换行" }
        if t == "总管" { return "「总管」是第一层的名字，bot 不能叫这个" }
        for e in entries() where e.key != except && e.kind != .coordinator && e.error == nil {
            if e.name.compare(t, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame { return "和「\(e.name)」重名了，换一个名字（总管是按名字认 bot 的）" }
        }
        return nil
    }

    /// 文件名（键）能不能用：只能是英文字母、数字、- 和 _（命令里要写它）
    static func checkKey(_ k: String, except: String? = nil) -> String? {
        if k.isEmpty { return "文件名不能空着" }
        if k.count > 40 { return "文件名太长了，最多 40 个字符" }
        let ok = k.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_" }
        if !ok || k.hasPrefix("_") || k.hasPrefix("-") { return "文件名「\(k)」不合法：只能用英文字母、数字、- 和 _，不能以 - 或 _ 开头" }
        if k == coordinatorKey || k == "overrides" { return "「\(k)」是桌宠自己用的，换一个" }
        if k != except {
            let fm = FileManager.default
            if fm.fileExists(atPath: basePath(k)) || entries().contains(where: { $0.key.lowercased() == k.lowercased() && $0.key != except }) {
                return "已经有文件名叫「\(k)」的 bot 了，换一个"
            }
        }
        return nil
    }

    /// 从名字生成文件名：中文转拼音、只留英文字母数字，重了就加 -2、-3
    static func slug(_ name: String) -> String {
        let latin = (name.applyingTransform(.toLatin, reverse: false) ?? name).applyingTransform(.stripDiacritics, reverse: false) ?? name
        var s = ""
        for ch in latin.lowercased().unicodeScalars {
            if ch.isASCII && CharacterSet.alphanumerics.contains(ch) { s.unicodeScalars.append(ch) }
            else if !s.hasSuffix("-") { s += "-" }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if s.count > 30 { s = String(s.prefix(30)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
        if s.isEmpty || s.first?.isNumber == true { s = "bot" + (s.isEmpty ? "" : "-" + s) }
        var k = s, n = 2
        while checkKey(k) != nil { k = "\(s)-\(n)"; n += 1 }
        return k
    }

    static func template(name: String) -> String {
        """
        # \(name)

        ## 这个 bot 管什么

        （写清楚它负责哪类事、主人通常会怎么说。总管按上面的「一句话职责」决定交不交给它。）

        ## 怎么做

        - 能用的命令见上面的通用规则；没勾能力的话，它要数据或改东西就叫负责的 bot。
        - 命令里写 {{CLI}}，桌宠会换成自己的命令行路径。

        ## 什么时候叫别的 bot

        - 需要别的 bot 的数据或操作时，用 bot ask 交给它，拿到结果接着干。
        """
    }

    /// 新建一个自定义 bot，返回它的键
    static func create(name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let why = checkName(n) { throw Failure.reason(why) }
        let key = slug(n)
        let d = BotDoc(key: key, name: n, brief: "", caps: [], builtin: false, body: template(name: n))
        try FileManager.default.createDirectory(atPath: AssistFiles.helpers, withIntermediateDirectories: true)
        try d.text.write(toFile: basePath(key), atomically: true, encoding: .utf8)
        return key
    }

    /// 自定义 bot 改文件名（键）
    static func rename(_ key: String, to new: String) throws {
        guard key != coordinatorKey, !isBuiltin(key) else { throw Failure.reason("内置 bot 和总管不能改文件名") }
        if new == key { return }
        if let why = checkKey(new, except: key) { throw Failure.reason(why) }
        try FileManager.default.moveItem(atPath: basePath(key), toPath: basePath(new))
    }

    /// 删除自定义 bot
    static func delete(_ key: String) throws {
        if key == coordinatorKey { throw Failure.reason("总管不能删") }
        if isBuiltin(key) { throw Failure.reason("内置 bot 不能删，改坏了可以点「恢复默认」") }
        let fm = FileManager.default
        guard fm.fileExists(atPath: basePath(key)) else { throw Failure.reason("说明文件已经不在了") }
        try fm.removeItem(atPath: basePath(key))
        try? fm.removeItem(atPath: overridePath(key))
    }

    /// 内置 bot / 总管回到内置那份
    static func restore(_ key: String) {
        try? FileManager.default.removeItem(atPath: overridePath(key))
    }
}
