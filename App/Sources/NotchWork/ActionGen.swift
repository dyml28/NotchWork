import Foundation

// MARK: - 新建动作：主人说一句想做什么 → 判断「直接跑脚本」还是「交给 AI」→ 生成表单
// 先用规则判断；规则拿不准，查历史对话里 AI 反复跑过的命令；历史里也没有，后台让 Kiro 先只读看看相关目录、
// 判断能不能写成固定脚本，能就直接写出来（脚本优先），写不了才交给 AI；Kiro 也失败就当作交给 AI。

struct ActionGenResult {
    /// ai / script
    var mode: String
    var name: String
    var icon: String
    /// 提示词（ai）或命令（script）
    var text: String
    var params: [ParamDraft] = []
    var tools: [String] = ["fs_read", "grep", "glob"]
    /// Kiro 判断会对外写或删东西（规则方式按字眼判断，在表单里做）
    var writes: Bool = false
    var why: String
    /// rule 规则判断 / history 从历史对话找到 / kiro Kiro 判断 / fallback Kiro 失败后退回
    var by: String
    /// 执行目录（从历史对话里找到时按历史填）
    var cwd: String = ""
    /// 查过历史但没找到时为 true（判断说明里写一句）
    var historyMissed = false
    /// Kiro 新写脚本的依据（看了哪些文件 / 仓库）
    var basis: String = ""
    /// 脚本里有切换分支的命令（违反主人规则），说明里提醒
    var branchRisk = false
    /// 判断说明的开头（新建时是「规则判断不了，」；固化、手动切到脚本时不写）
    var lead = "规则判断不了，"
}

/// 判断进行到哪一步（界面上显示）
enum GenPhase: Sendable { case rule, history, kiro }

enum ActionGen {
    static let scriptExts: Set<String> = ["sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "php", "swift", "command", "applescript", "scpt"]
    static let commandWords: Set<String> = [
        "ls", "cd", "git", "python", "python3", "node", "npm", "npx", "pnpm", "yarn", "bash", "sh", "zsh", "ruby", "perl", "php", "make",
        "docker", "kubectl", "curl", "wget", "rsync", "scp", "ssh", "cp", "mv", "rm", "mkdir", "find", "grep", "rg", "open", "brew", "swift",
        "java", "mvn", "gradle", "go", "cargo", "tar", "zip", "unzip", "du", "df", "ps", "kill", "pkill", "killall", "osascript", "echo",
        "cat", "tail", "head", "wc", "sed", "awk", "jq", "pip", "pip3", "launchctl", "defaults", "chmod", "chown", "touch", "ln", "xcodebuild",
        "pod", "uv", "deno", "bun", "lsof", "top", "date", "mdfind", "pbcopy", "pbpaste", "say", "sqlite3", "psql", "mysql", "redis-cli",
        "gh", "orca", "kiro-cli", "linky", "yzj", "rsync", "sudo", "env", "export", "source", "./",
    ]
    static let scriptPhrases = ["执行脚本", "跑脚本", "运行脚本", "跑这个脚本", "执行这个脚本", "跑这个命令", "执行这个命令", "运行这个命令",
                                "执行命令", "运行命令", "跑命令", "跑一下命令", "执行这条", "跑这条", "运行这条", "这条命令", "这几条命令"]
    static let aiWords = ["看一下", "看看", "总结", "分析", "判断", "检查", "写", "读", "整理", "有没有", "是否", "找出", "汇报", "告诉我",
                          "列出", "对比", "比较", "审查", "review", "翻译", "解释", "生成", "起草", "回复", "梳理", "提炼", "评估", "建议", "归纳", "提醒"]

    // MARK: 入口

    /// 先用规则；规则拿不准，查历史对话里 AI 反复跑过的命令；还没有，才问 Kiro。history / kiro 参数方便测试时替换
    static func generate(_ ask: String,
                         history: (String) async -> HistoryHit? = { await ActionHistory.find($0) },
                         kiro: (String) async -> Result<ActionGenResult, GenError> = { await askKiro($0) },
                         phase: @escaping @Sendable (GenPhase) async -> Void = { _ in }) async -> ActionGenResult {
        if let r = rule(ask) { return r }
        await phase(.history)
        if let h = await history(ask) { return fromHistory(h, ask: ask) }
        await phase(.kiro)
        switch await kiro(ask) {
        case .success(var r): r.historyMissed = true; return r
        case .failure(let e):
            var r = aiByRule(ask, why: "")
            r.by = "fallback"; r.historyMissed = true
            r.why = "规则判断不了，历史里没找到固定命令，问 Kiro 也没成功（\(e.message)），先按「交给 AI」处理，不对可以在上面手动切换"
            return r
        }
    }

    /// 主人选了「直接跑脚本」、命令框还空着：自动写脚本，不让主人自己输命令。
    /// 先查历史对话里 AI 反复跑过的命令；没有就让 Kiro（只读）写，带上那几段对话里 AI 跑过的命令做依据
    static func writeScript(_ ask: String, evidence: String = "",
                            history: (String) async -> HistoryHit? = { await ActionHistory.find($0) },
                            kiro: (String, String) async -> Result<ActionGenResult, GenError> = { await askKiro($0, evidence: $1, force: true) },
                            phase: @escaping @Sendable (GenPhase) async -> Void = { _ in }) async -> Result<ActionGenResult, GenError> {
        await phase(.history)
        if let h = await history(ask) { return .success(fromHistory(h, ask: ask)) }
        await phase(.kiro)
        switch await kiro(ask, evidence) {
        case .success(var r):
            guard r.mode == "script", !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(GenError(message: "Kiro 没写出脚本：" + r.why))
            }
            r.historyMissed = true; r.lead = ""
            return .success(r)
        case .failure(let e): return .failure(e)
        }
    }

    /// 「固化成动作」：和新建动作同一套判断。先查历史；没有就让 Kiro 判断能不能写成脚本，
    /// 那几段对话里 AI 实际跑过的命令是第一手依据。Kiro 失败返回 nil（保持候选原来的建议）
    static func judgeCandidate(_ c: ActionCandidate,
                               phase: @escaping @Sendable (GenPhase) async -> Void = { _ in }) async -> (ActionGenResult?, String) {
        let ask = candidateAsk(c)
        await phase(.history)
        let evidence = await ActionHistory.sessionCommands(sessions: c.sessions, examples: c.examples)
        if let h = await ActionHistory.find(ask) { return (fromHistory(h, ask: ask), evidence) }
        await phase(.kiro)
        if case .success(var r) = await askKiro(ask, evidence: evidence) {
            r.historyMissed = true; r.lead = ""
            if !evidence.isEmpty && r.mode == "script" && !r.basis.contains("对话") { r.basis = "参考了那几段对话里 AI 跑过的命令" + (r.basis.isEmpty ? "" : "；" + r.basis) }
            return (r, evidence)
        }
        return (nil, evidence)
    }

    /// 候选写成一句描述（给历史查找和 Kiro 用）
    static func candidateAsk(_ c: ActionCandidate) -> String {
        var parts = [c.title]
        if !c.what.isEmpty { parts.append(c.what) }
        if !c.examples.isEmpty { parts.append("主人以前的原话：" + c.examples.prefix(3).joined(separator: "；")) }
        if !c.prompt.isEmpty { parts.append("AI 整理的提示词草稿：" + c.prompt) }
        return parts.joined(separator: "\n")
    }

    /// 历史里找到的命令 → 「直接跑脚本」
    static func fromHistory(_ h: HistoryHit, ask: String) -> ActionGenResult {
        let writes = ActionDraft.writeWords.contains { h.command.lowercased().contains($0) }
        return ActionGenResult(mode: "script", name: aiName(ask), icon: icon(ask + " " + h.command, script: true), text: h.command, params: h.params,
                               tools: [], writes: writes, why: h.why, by: "history", cwd: h.cwd)
    }

    /// 规则能确定就返回结果；拿不准返回 nil
    static func rule(_ ask: String) -> ActionGenResult? {
        let s = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        // 1) 反引号 / 代码块里的命令
        if let cmd = codeCommand(s) {
            return script(cmd, ask: s, why: "描述里用反引号写了命令")
        }
        // 2) 本机存在的脚本文件
        if let (path, cmd) = scriptFile(s) {
            return script(cmd, ask: s, why: "描述里有脚本 \(path)，本机确实有这个文件")
        }
        // 3) 一条或几条命令
        if let cmd = plainCommand(s) {
            return script(cmd, ask: s, why: "描述就是一条命令（\(cmd.split(separator: " ").first.map(String.init) ?? "")…）")
        }
        // 4) 说了「执行脚本 / 跑命令」，但没写清是哪条：拿不准
        if scriptPhrases.contains(where: { s.contains($0) }) { return nil }
        // 5) 要读、要判断、要写说明的事
        if let w = aiWords.first(where: { s.lowercased().contains($0) }) {
            return aiByRule(s, why: "要「\(w)」，需要读内容、做判断，不是固定命令")
        }
        return nil
    }

    // MARK: 规则：找命令

    /// ```代码块``` 或 `行内命令`
    static func codeCommand(_ s: String) -> String? {
        if let r = s.range(of: "```(?:[a-zA-Z]*\\n)?([\\s\\S]*?)```", options: .regularExpression) {
            let body = String(s[r]).replacingOccurrences(of: "^```[a-zA-Z]*\\n?", with: "", options: .regularExpression)
                .replacingOccurrences(of: "```$", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { return body }
        }
        guard let re = try? NSRegularExpression(pattern: "`([^`\\n]+)`") else { return nil }
        let ns = s as NSString
        let parts = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
        // 行内反引号可能只是标一个名字：至少一个看起来像命令
        let cmds = parts.filter { p in
            let first = p.split(separator: " ").first.map(String.init) ?? ""
            return commandWords.contains(first) || first.hasPrefix("./") || first.hasPrefix("~/") || first.hasPrefix("/") || p.contains(" ")
        }
        return cmds.isEmpty ? nil : cmds.joined(separator: "\n")
    }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { v in
            (0x4E00...0x9FFF).contains(v.value) || (0x3000...0x303F).contains(v.value) || (0xFF00...0xFFEF).contains(v.value) || (0x3400...0x4DBF).contains(v.value)
        }
    }

    static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }

    /// 描述里本机存在的脚本文件：返回（写法, 命令）
    static func scriptFile(_ s: String) -> (String, String)? {
        guard let re = try? NSRegularExpression(pattern: "(?:~|\\.{1,2})?/[^\\s，。、；;,'\"`（）()「」<>|&]+") else { return nil }
        let ns = s as NSString
        let fm = FileManager.default
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            var tok = ns.substring(with: m.range)
            // 后面可能粘着中文（~/x.sh参数是…），一点点去掉再试
            while !tok.isEmpty {
                var isDir: ObjCBool = false
                let full = expand(tok)
                if fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue {
                    let ext = (full as NSString).pathExtension.lowercased()
                    if scriptExts.contains(ext) || fm.isExecutableFile(atPath: full) {
                        let start = ns.range(of: tok, options: [], range: m.range).location
                        return (tok, commandAround(s, tokStart: start, tok: tok, ext: ext, executable: fm.isExecutableFile(atPath: full)))
                    }
                    break
                }
                guard let last = tok.last, isCJK(last) || "：:".contains(last) else { break }
                tok.removeLast()
            }
        }
        return nil
    }

    /// 脚本路径前后连着的英文部分就是命令（python3 ~/x.py --days 7）；前面没写解释器就按扩展名补上
    static func commandAround(_ s: String, tokStart: Int, tok: String, ext: String, executable: Bool) -> String {
        let chars = Array(s)
        let ns = s as NSString
        // NSString 下标转 Character 下标
        let prefixChars = Array(ns.substring(to: tokStart))
        var i = prefixChars.count
        while i > 0, !isCJK(prefixChars[i - 1]), prefixChars[i - 1] != "\n" { i -= 1 }
        var before = String(prefixChars[i...]).trimmingCharacters(in: .whitespaces)
        var j = prefixChars.count + Array(tok).count
        while j < chars.count, !isCJK(chars[j]), chars[j] != "\n" { j += 1 }
        let after = String(chars[(prefixChars.count + Array(tok).count)..<j]).trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".。,，;；"))
        // 前面只保留从命令词开始的部分
        let words = before.split(separator: " ").map(String.init)
        if let k = words.firstIndex(where: { commandWords.contains($0) }) { before = words[k...].joined(separator: " ") } else { before = "" }
        var cmd: String
        if !before.isEmpty { cmd = before + " " + tok }
        else if executable && ext != "py" && ext != "js" { cmd = tok }
        else {
            let run: [String: String] = ["sh": "bash", "bash": "bash", "zsh": "zsh", "py": "python3", "js": "node", "mjs": "node", "cjs": "node",
                                         "ts": "npx tsx", "rb": "ruby", "pl": "perl", "php": "php", "swift": "swift", "command": "zsh",
                                         "applescript": "osascript", "scpt": "osascript"]
            cmd = (run[ext].map { $0 + " " } ?? "") + tok
        }
        if !after.isEmpty { cmd += " " + after }
        return cmd
    }

    static let leadVerbs = "^(?:帮我|请|麻烦|你)?(?:直接)?(?:执行|运行|跑|跑一下|执行一下|运行一下|帮我跑)?(?:一下)?(?:这个|这条|下面的|以下)?(?:命令|脚本)?[:：]?\\s*"

    /// 整句（去掉「帮我执行」之类）就是命令，或每行都是命令
    static func plainCommand(_ s: String) -> String? {
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var cmds: [String] = []
        for (n, line) in lines.enumerated() {
            let body = line.replacingOccurrences(of: leadVerbs, with: "", options: .regularExpression)
            if let c = commandPrefix(body) { cmds.append(c) }
            else if n == 0 && lines.count > 1 && !body.contains(where: { !isCJK($0) && $0 != " " }) { continue }   // 第一行是「执行下面几条：」这样的说明
            else { return nil }
        }
        return cmds.isEmpty ? nil : cmds.joined(separator: "\n")
    }

    /// 开头是命令词、后面至少跟一个英文参数，取到中文出现为止；后面剩下的中文不能太长（太长说明是在描述一件事）
    static func commandPrefix(_ body: String) -> String? {
        let chars = Array(body)
        var j = 0
        while j < chars.count, !isCJK(chars[j]) || pathContinues(chars, j) { j += 1 }
        let cmd = String(chars[0..<j]).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
        let words = cmd.split(separator: " ").map(String.init)
        guard words.count >= 2 || (words.count == 1 && (words[0].hasPrefix("./") || words[0].hasPrefix("~/"))),
              let first = words.first, commandWords.contains(first) || first.hasPrefix("./") else { return nil }
        let rest = String(chars[j...]).trimmingCharacters(in: .whitespaces)
        return rest.count <= 8 ? cmd : nil
    }

    /// 路径中间的中文（~/Work/个人流程优化）不算命令结束
    static func pathContinues(_ chars: [Character], _ j: Int) -> Bool {
        var k = j
        while k > 0, chars[k - 1] != " " { k -= 1 }
        let word = String(chars[k..<j])
        guard word.contains("/") else { return false }
        var e = j
        while e < chars.count, chars[e] != " ", !"，。；、".contains(chars[e]) { e += 1 }
        return FileManager.default.fileExists(atPath: expand(String(chars[k..<e])))
    }

    // MARK: 规则：参数、名称、图标、工具

    static let paramKeys: [(String, String)] = [("环境", "env"), ("天数", "days"), ("几天", "days"), ("分支", "branch"), ("目录", "dir"), ("文件夹", "dir"),
                                                 ("仓库", "repo"), ("项目", "project"), ("文件", "file"), ("版本", "version"), ("日期", "date"),
                                                 ("端口", "port"), ("关键词", "keyword"), ("关键字", "keyword"), ("数量", "count"), ("个数", "count"),
                                                 ("编号", "id"), ("名称", "name"), ("名字", "name"), ("名", "name")]
    static let flagLabels: [String: String] = ["days": "天数", "day": "天数", "env": "环境", "branch": "分支", "limit": "数量", "count": "数量",
                                               "port": "端口", "hours": "小时数", "n": "数量", "since": "从哪天起", "dir": "目录"]

    static func key(for label: String) -> String {
        paramKeys.first { label.contains($0.0) }?.1 ?? "arg"
    }

    /// 「参数是环境名和天数」→ ["环境名", "天数"]
    static func mentionedParams(_ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "(?:参数(?:是|为|有|：|:)|传入|传进去|带上|要填)\\s*([^，。,；;\\n]+)") else { return [] }
        let ns = s as NSString
        var out: [String] = []
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            for p in ns.substring(with: m.range(at: 1)).components(separatedBy: CharacterSet(charactersIn: "和、/及与")) {
                let t = p.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty, t.count <= 12, !out.contains(t) { out.append(t) }
            }
        }
        return out
    }

    static func uniqueKey(_ k: String, _ used: [ParamDraft]) -> String {
        var key = k, n = 2
        while used.contains(where: { $0.key == key }) { key = "\(k)\(n)"; n += 1 }
        return key
    }

    static func script(_ cmd: String, ask: String, why: String) -> ActionGenResult {
        var c = cmd
        var params: [ParamDraft] = []
        // 命令里 --days 7 这种数字值 → 参数，默认值就是原来的数
        if let re = try? NSRegularExpression(pattern: "--([A-Za-z][A-Za-z0-9_-]*)(=|\\s+)(\\d+)\\b") {
            let ns = c as NSString
            var out = c
            for m in re.matches(in: c, range: NSRange(location: 0, length: ns.length)).reversed() {
                let flag = ns.substring(with: m.range(at: 1)), sep = ns.substring(with: m.range(at: 2)), val = ns.substring(with: m.range(at: 3))
                let k = uniqueKey(flag.replacingOccurrences(of: "-", with: "_"), params)
                params.insert(ParamDraft(key: k, label: flagLabels[flag] ?? flag, kind: "text", defaultValue: val), at: 0)
                out = (out as NSString).replacingCharacters(in: m.range, with: "--\(flag)\(sep)\"$P_\(k)\"")
            }
            c = out
        }
        // 描述里说了「参数是环境名」：加在命令最后
        for label in mentionedParams(ask) {
            let k0 = key(for: label)
            if params.contains(where: { $0.key == k0 || $0.label == label }) { continue }
            let k = uniqueKey(k0, params)
            params.append(ParamDraft(key: k, label: label, kind: k0 == "dir" ? "folder" : "text"))
            c += " \"$P_\(k)\""
        }
        return ActionGenResult(mode: "script", name: scriptName(cmd), icon: icon(ask + " " + cmd, script: true), text: c, params: params, tools: [], why: why, by: "rule")
    }

    static func scriptName(_ cmd: String) -> String {
        let words = cmd.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
        if let f = words.first(where: { w in let e = (w as NSString).pathExtension.lowercased(); return w.contains("/") && scriptExts.contains(e) }) {
            return "跑 " + ((f as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        let first = words.first.map { ($0 as NSString).lastPathComponent } ?? "命令"
        let second = words.dropFirst().first(where: { !$0.hasPrefix("-") }).map { $0.contains("/") ? ($0 as NSString).lastPathComponent : $0 }
        return String(("执行 " + first + (second.map { " " + $0 } ?? "")).prefix(16))
    }

    static let fillers = ["帮我", "请你", "请", "麻烦", "每天", "每周", "每次", "定期", "一下", "给我", "帮忙", "你"]

    static func aiName(_ s: String) -> String {
        var t = s
        for f in fillers { t = t.replacingOccurrences(of: f, with: "") }
        t = t.trimmingCharacters(in: .whitespaces)
        let clause = t.split(whereSeparator: { "，。,.；;！!？?\n".contains($0) }).first.map(String.init) ?? t
        // 不在英文单词中间截断
        var out = ""
        for w in clause.split(separator: " ", omittingEmptySubsequences: false) {
            let next = out.isEmpty ? String(w) : out + " " + w
            if next.count > 12 { if out.isEmpty { out = String(w.prefix(12)) }; break }
            out = next
        }
        return out.isEmpty ? "新动作" : out
    }

    static func icon(_ s: String, script: Bool) -> String {
        let t = s.lowercased()
        let table: [([String], String)] = [
            (["部署", "deploy", "发布", "上线"], "🚀"), (["清理", "clean", "删除", "rm "], "🧹"), (["推送", "提交", "git", "commit", "push"], "📤"),
            (["日报", "周报", "总结", "写", "起草"], "📝"), (["缺陷", "bug"], "🐛"), (["统计", "数一下", "多少", "wc"], "📊"),
            (["目录", "文件", "ls"], "📂"), (["测试", "test"], "✅"), (["日程", "日历", "会议"], "📅"), (["看", "查", "检查", "找", "搜"], "🔍"),
        ]
        // 交给 AI 的「看一下有没有没推送的提交」是在查，不是在推
        let rows = script ? table : [table[9]] + table.dropLast()
        return rows.first { $0.0.contains { t.contains($0) } }?.1 ?? (script ? "🔧" : "⚡️")
    }

    static func aiTools(_ s: String) -> [String] {
        let t = s.lowercased()
        var tools = ["fs_read", "grep", "glob"]
        if ["git", "提交", "分支", "日志", "命令", "进程", "端口", "编译", "构建", "跑测试", "推送", "仓库", "diff"].contains(where: { t.contains($0) }) { tools.append("execute_bash") }
        if ["网页", "联网", "网上", "搜一下网", "官网", "http"].contains(where: { t.contains($0) }) { tools += ["web_search", "web_fetch"] }
        if ["写到", "保存到", "写进", "存到", "生成文件", "写文件"].contains(where: { t.contains($0) }) { tools.append("fs_write") }
        return tools
    }

    static func aiByRule(_ ask: String, why: String) -> ActionGenResult {
        var p = ask.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^(?:帮我|请你|请|麻烦)", with: "", options: .regularExpression)
        var params: [ParamDraft] = []
        for label in mentionedParams(ask) {
            let k = uniqueKey(key(for: label), params)
            params.append(ParamDraft(key: k, label: label, kind: k.hasPrefix("dir") ? "folder" : "text"))
            p += "\n\(label)：{{\(k)}}"
        }
        return ActionGenResult(mode: "ai", name: aiName(ask), icon: icon(ask, script: false), text: p, params: params, tools: aiTools(ask), why: why, by: "rule")
    }

    // MARK: Kiro 判断

    struct GenError: Error { var message: String }

    static let readTools = ["fs_read", "grep", "glob"]
    static let kiroTimeout: TimeInterval = 180

    /// evidence：以前那几段对话里 AI 实际跑过的命令（第一手依据）；force：主人已经选了「直接跑脚本」，必须写出脚本
    static func kiroPrompt(_ ask: String, evidence: String = "", force: Bool = false) -> String {
        let h = NSHomeDirectory()
        let task = force
            ? "主人已经选了「直接跑脚本」，要你把下面这件事写成一个每次照着跑的 zsh 脚本。必须给出 mode=script 和可以直接执行的脚本，不要交给 AI，也不要让主人自己写命令。"
            : "主人想把下面这件事做成桌宠上的一个按钮。请你先判断：这件事能不能写成一个每次照着跑的 zsh 脚本？\n原则：能用脚本做的优先写成脚本（mode=script），只有脚本确实做不了才交给 AI（mode=ai）。"
        let ev = evidence.isEmpty ? "" : """

        以前主人让 AI 做这件事时，AI 实际跑过的命令如下（按时间先后，已截短）。这是第一手依据：脚本优先照这些命令来写（去掉看一看、试错的命令，留下真正干活的步骤，路径、端口、脚本名照抄）：
        \(evidence)

        """
        let aiRule = force ? "" : """

        只有这些情况才交给 AI（mode=ai），并在 why 里写清为什么脚本做不了：
        - 每次都要看情况判断：读代码定位问题、看结果再决定下一步、评估好坏；
        - 需要理解或写自然语言内容：总结、写文案、写回复、翻译；
        - 需要的信息脚本拿不到（只在人脑里、要登录网页人工看等）。
        """
        return """
        【桌宠后台：新建一键动作】这是后台自动执行，旁边没人回答问题：不要运行 worktrack，不要登记对话跟进。
        你只能读文件和搜索（fs_read、grep、glob），不能跑命令、不能写文件；只看、不改任何东西。
        \(task)
        \(ev)

        写脚本前，可以先只读看一下相关目录：描述里提到的仓库或目录、里面已有的 .sh、Makefile、package.json、打包或构建配置等，按实际情况写命令，不要凭空编路径。
        主人的主目录是 \(h)，工作目录多在 \(h)/Work 下；描述里写了 ~ 就是 \(h)。看不清在哪个目录时，用 glob 搜一下，最多看几个文件就够，不要通读整个仓库。

        写脚本的要求：
        - 能直接在 zsh 里跑，一条或几条命令都行；需要时用 set -e。
        - 每次会变的部分（分支名、版本号、目录、编号、天数等）写成 "$P_参数名"（参数名用英文），在 params 里列出，默认值用描述里给的值。
        - 执行目录填在 cwd（绝对路径）；不需要特定目录就给空字符串。
        - 不得切换主人本地仓库的当前分支：不能在原目录里 git checkout / git switch。需要别的分支时，用 git worktree add 到临时目录（mktemp -d）里做，做完 git worktree remove。
        - 删除文件要限定范围、能看清删了什么（比如先列出再删）。
        - 「要看现在环境是什么状态、用哪个代码目录」不算脚本做不了：在脚本里自己检查（端口是否被占用、服务是否在跑、目录是否存在、进程在不在），按检查结果走不同分支；或者把目录做成参数。比如「已经有本地环境在跑就先停掉再启动」，就写成先查端口或进程、在跑就停、再启动。
        - 跑完打印清楚结果（访问地址、用的哪个目录、成功还是失败），失败时退出码不为 0。
        \(aiRule)

        主人的描述：
        \(ask)

        只输出一个 JSON 对象，不要任何别的文字，也不要代码围栏：
        {"mode":"script 或 ai","name":"按钮名称，中文 8 个字以内","icon":"一个表情",
         "script":"mode=script 时的 zsh 脚本；会变的值用 \\"$P_参数名\\" 引用；mode=ai 时给空字符串",
         "cwd":"mode=script 时的执行目录（绝对路径），不需要就给空字符串",
         "prompt":"mode=ai 时给 AI 的提示词，每次会变的地方用 {{参数名}} 占位；mode=script 时给空字符串",
         "params":[{"key":"英文参数名","label":"中文说明","kind":"text|folder|choice","options":["仅 choice 需要"],"default":"默认值，可空"}],
         "tools":["mode=ai 时需要的工具，只从 fs_read、grep、glob、web_search、web_fetch、execute_bash、fs_write 里选，够用就好；mode=script 时给空数组"],
         "writes":会不会对外写东西或删东西（推送、提交、发消息、提缺陷、改状态、删除文件）,
         "why":"mode=script：一句话说脚本按什么做（比如「用 find 找出 30 天前的文件再删」）；mode=ai：一句话说为什么脚本做不了",
         "basis":"mode=script 时写依据：看了哪个文件、仓库或目录（没看就写「按常用命令写的」）；mode=ai 给空字符串"}
        """
    }

    /// 脚本里有没有在原目录切分支（git checkout 分支 / git switch），用 worktree 的不算
    static func switchesBranch(_ script: String) -> Bool {
        let low = script.lowercased()
        // git checkout -- 文件（恢复文件）不算切分支
        guard low.range(of: "git\\s+(-c\\s+\\S+\\s+)*(switch\\b|checkout\\s+(?!--\\s))", options: .regularExpression) != nil else { return false }
        return !low.contains("git worktree add")
    }

    static func askKiro(_ ask: String, evidence: String = "", force: Bool = false) async -> Result<ActionGenResult, GenError> {
        guard let kiro = ActionProc.kiroPath() else { return .failure(GenError(message: "本机没找到 kiro-cli")) }
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("notchwork-actgen")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 只放开读文件和搜索（--v2 下名单真的会拦）：能看目录、看已有脚本，不能跑命令、不能写文件
        let args = ["chat", "--no-interactive", "--v2", "--trust-tools=" + readTools.joined(separator: ","), "--output-format", "stream-json", kiroPrompt(ask, evidence: evidence, force: force)]
        let o = await ActionProc.run(kiro, args, cwd: dir, env: ActionProc.env(), timeout: kiroTimeout)
        let p = ActionProc.parse(o.out)
        if o.timedOut { return .failure(GenError(message: "超过 \(Int(kiroTimeout / 60)) 分钟没回答")) }
        if let e = p.error { return .failure(GenError(message: "kiro 报错：" + String(e.prefix(80)))) }
        guard let r = parseKiro(p.text, ask: ask) else {
            return .failure(GenError(message: p.text.isEmpty ? "kiro 没有给出结果" : "结果不是预期的格式"))
        }
        return .success(r)
    }

    static func parseKiro(_ text: String, ask: String) -> ActionGenResult? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any] else { return nil }
        let script = ((o["script"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = ((o["prompt"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var mode = (o["mode"] as? String) == "script" ? "script" : "ai"
        if mode == "script" && script.isEmpty { mode = "ai" }
        let allowed = Set(actionToolChoices.map { $0.id })
        var tools = ((o["tools"] as? [String]) ?? []).filter { allowed.contains($0) }
        if mode == "ai" && tools.isEmpty { tools = ["fs_read", "grep", "glob"] }
        let params: [ParamDraft] = ((o["params"] as? [[String: Any]]) ?? []).compactMap { p in
            guard let k = p["key"] as? String, !k.isEmpty else { return nil }
            var d = ParamDraft(key: k, label: (p["label"] as? String) ?? k)
            let kind = (p["kind"] as? String) ?? "text"
            d.kind = ["folder", "choice"].contains(kind) ? kind : "text"
            d.options = ((p["options"] as? [Any]) ?? []).map { "\($0)" }.joined(separator: ", ")
            d.defaultValue = (p["default"] as? String) ?? ""
            return d
        }
        let name = ((o["name"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        var why = ((o["why"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        if why.isEmpty { why = "Kiro 的判断" }
        let basis = ((o["basis"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cwd = mode == "script" ? (((o["cwd"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath : ""
        return ActionGenResult(mode: mode, name: name.isEmpty ? aiName(ask) : name,
                               icon: ((o["icon"] as? String) ?? "").isEmpty ? icon(ask, script: mode == "script") : (o["icon"] as! String),
                               text: mode == "script" ? script : (prompt.isEmpty ? ask : prompt),
                               params: params, tools: mode == "script" ? [] : tools, writes: (o["writes"] as? Bool) ?? false, why: why, by: "kiro",
                               cwd: cwd, basis: mode == "script" ? basis : "", branchRisk: mode == "script" && switchesBranch(script))
    }
}

extension ActionGenResult {
    /// 表单顶部显示的那句话
    var verdict: String {
        let how = mode == "script" ? "直接跑脚本，不经过 AI" : "交给 AI"
        switch by {
        case "history": return "判断为：\(how)（查了历史对话：\(why)）"
        case "kiro" where mode == "script":
            let b = basis.isEmpty ? "" : "（依据：\(basis)）"
            let risk = branchRisk ? "注意：脚本里有在原目录切分支的命令，不符合「不切换本地分支」的规则，请改成用 git worktree 再保存。" : ""
            return "判断为：\(how)（\(lead)\(historyMissed ? "历史里没跑过，" : "")Kiro 按「\(why)」写成了脚本\(b)）。这是新写的脚本，第一次跑前看一眼。\(risk)"
        case "kiro": return "判断为：\(how)（\(lead)\(historyMissed ? "历史里没跑过，" : "")Kiro 判断写不成脚本：\(why)）"
        case "fallback": return "判断为：\(how)（\(why)）"
        default: return "判断为：\(how)（因为\(why)）"
        }
    }
}
