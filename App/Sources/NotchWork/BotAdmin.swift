import Foundation

// MARK: - 客户端「助手」页：维护总管的分派规则和所有 bot 的定义（名字、负责的事项、能力）
// 文件放在 assistant/helpers/：
//   - <键>.md：一个 bot。桌宠自带的（文件头 builtin: true）每次 install.sh 都会更新；其余是主人自己建的（自定义）。
//   - coordinator.md：总管。
//   - overrides/<键>.md：主人改过的内置 bot / 总管。读的时候优先用它，install.sh 不碰这个文件夹，所以重装不会盖掉主人的修改。
//     「恢复默认」就是删掉这份覆盖文件，回到内置那份。
// 自定义 bot 直接改它自己的文件；能改名、能删。内部编号（文件名）是桌宠自己生成的，改名不改它，界面上不出现。内置 bot 和总管不能删。

/// 一份 bot 定义：名字、负责的事项（多行，原样保留，不替换 {{CLI}}）、能力
struct BotDoc: Equatable {
    var key: String
    var name: String
    var brief: String
    var caps: [String]
    var builtin: Bool

    /// 认法和 AssistFiles.parse 一样（含旧格式：一行 brief + 旧说明里留下的内容，合成负责的事项）
    static func from(key: String, text t: String) -> BotDoc {
        let s = AssistFiles.parse(key: key, text: t)
        return BotDoc(key: key, name: s.name, brief: s.brief, caps: s.caps, builtin: s.builtin)
    }

    /// 存成新格式（format: 2）：负责的事项放在文件头下面，换行原样保留
    var text: String {
        let n = name.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        var h = "---\nname: \(n)\ncaps: \(caps.joined(separator: ", "))\n"
        if builtin { h += "builtin: true\n" }
        h += "format: 2\n---\n"
        let b = brief.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        return h + (b.isEmpty ? "" : b + "\n")
    }
}

/// 桌宠应用给主人看的名字（程序坞、窗口标题、通知、bot 的自我介绍）。Bundle ID、可执行文件名、.app 文件名、数据目录仍是旧的，改名不影响授权和数据
let appName = "无彡序狂想曲の残响圣匣"

/// 总管给主人看的名字。内部键、文件名、存档里仍用 coordinator / 总管的旧写法，改名不影响旧数据
let bossName = "彼岸终焉の断罪代行者·改"

enum BotAdmin {
    static let coordinatorKey = "coordinator"
    /// 主人以前改过、存着旧名字的总管说明，读出来时换成新名字
    static func renameBoss(_ t: String) -> String {
        t.replacingOccurrences(of: "桌宠「个人工作台」", with: "桌宠「\(appName)」").replacingOccurrences(of: "总管", with: bossName)
    }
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

    /// 能力（notchctl 的命令组）在页面上的说法：取能力说明文件头里的名字和一句话，没有就用下面这份
    static func capLabel(_ g: String) -> String {
        let m = AssistCaps.meta(g)
        if m.name != g { return m.brief.isEmpty ? m.name : m.name + "（" + m.brief + "）" }
        return capLabels[g] ?? g
    }
    static let capLabels: [String: String] = [
        "issue": "工作项（看、同步、判断进度）",
        "todo": "AI 待办（看、回答 AI 等我回答的问题）",
        "note": "备忘（列出、搜索、新建、修改、删除）",
        "conv": "对话跟进和待测（列出、回复、标结束、标测完）",
        "run": "进行中（正在跑的 AI 会话：看、发消息、停止）",
        "action": "动作（列出、运行、看结果、新建）",
    ]

    /// external：主人注册进来的外部 bot（Orca bot / Build 智能体），不是文件，存在 external.json
    enum Kind: Equatable { case coordinator, builtin, custom, external }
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
            throw Failure.reason(FileManager.default.fileExists(atPath: path) ? "这个 bot 的内容读不出来（没有读的权限）" : "这个 bot 已经不在了（可能被删了）")
        }
        guard let t = String(data: d, encoding: .utf8) else { throw Failure.reason("这个 bot 的内容读不出来（被别的程序改坏了）。内置的点「恢复默认」，自己建的删掉重建") }
        return t
    }

    /// 左边列表：总管在最上面，下面是所有 bot（内置在前），读不出来的也列出来并写原因；编号不合法的不是桌宠建的，用不到，不列
    static func entries() -> [Entry] {
        var out: [Entry] = []
        let cp = effectivePath(coordinatorKey)
        var ce = Entry(key: coordinatorKey, name: bossName, kind: .coordinator, file: cp)
        if !FileManager.default.fileExists(atPath: basePath(coordinatorKey)) { ce.error = "缺少\(bossName)的分派规则，重新安装一次桌宠" }
        else { do { _ = try read(cp) } catch { ce.error = reason(error) } }
        out.append(ce)
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: AssistFiles.helpers)) ?? [])
            .filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") && !$0.hasPrefix("_") && $0 != coordinatorKey + ".md" }
        var bots: [Entry] = []
        for f in files {
            let key = String(f.dropLast(3))
            let p = effectivePath(key)
            guard AssistFiles.validKey(key) else { continue }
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
        let ext = ExternalBots.all().map { Entry(key: $0.key, name: $0.name, kind: .external, file: "") }
        return out + bots + ext
    }

    static func isBuiltin(_ key: String) -> Bool {
        guard let t = try? read(basePath(key)) else { return false }
        return BotDoc.from(key: key, text: t).builtin
    }

    // MARK: 读写

    static func doc(_ key: String) throws -> BotDoc { BotDoc.from(key: key, text: try read(effectivePath(key))) }
    static func coordinatorText() throws -> String { renameBoss(try read(effectivePath(coordinatorKey))) }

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
            guard fm.fileExists(atPath: basePath(key)) else { throw Failure.reason("这个 bot 已经不在了（可能被删了）") }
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
        AssistFiles.forgetNames()
        return why
    }

    static func saveCoordinator(_ text: String) throws { try write(coordinatorKey, text) }

    /// 名字能不能用：nil = 可以
    static func checkName(_ n: String, except: String? = nil) -> String? {
        let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "名字不能空着" }
        if t.count > 24 { return "名字太长了，最多 24 个字" }
        if t.contains("\n") || t.contains("\r") { return "名字里不能换行" }
        if t == "总管" || t == bossName { return "「\(bossName)」是第一层的名字，bot 不能叫这个" }
        for e in entries() where e.key != except && e.kind != .coordinator && e.error == nil {
            if e.name.compare(t, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame { return "名字重复：已经有一个叫「\(e.name)」的 bot 了，换一个名字" }
        }
        return nil
    }

    /// 新 bot 的内部编号：桌宠自己生成（b 加 8 位随机字母数字），不重复；主人看不到
    static func newKey() -> String {
        let fm = FileManager.default
        while true {
            let k = "b" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            if !fm.fileExists(atPath: basePath(k)) && !fm.fileExists(atPath: overridePath(k)) { return k }
        }
    }

    /// 新建一个自定义 bot，返回它的键
    static func create(name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let why = checkName(n) { throw Failure.reason(why) }
        let key = newKey()
        let d = BotDoc(key: key, name: n, brief: "", caps: [], builtin: false)
        try FileManager.default.createDirectory(atPath: AssistFiles.helpers, withIntermediateDirectories: true)
        try d.text.write(toFile: basePath(key), atomically: true, encoding: .utf8)
        AssistFiles.forgetNames()
        return key
    }

    /// 删除自定义 bot
    static func delete(_ key: String) throws {
        if key == coordinatorKey { throw Failure.reason("\(bossName)不能删") }
        if isBuiltin(key) { throw Failure.reason("内置 bot 不能删，改坏了可以点「恢复默认」") }
        let fm = FileManager.default
        guard fm.fileExists(atPath: basePath(key)) else { throw Failure.reason("这个 bot 已经不在了") }
        try fm.removeItem(atPath: basePath(key))
        try? fm.removeItem(atPath: overridePath(key))
        AssistRuntimes.remove(key)
    }

    /// 内置 bot / 总管回到内置那份
    static func restore(_ key: String) {
        try? FileManager.default.removeItem(atPath: overridePath(key))
    }
}
