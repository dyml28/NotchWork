import Foundation

// MARK: - 新建动作：从主人本机的 AI 对话历史里找「AI 反复帮他跑过的同一个命令」
// 只读：用 rg（没有就用 grep）把历史里 AI 执行过的命令行挑出来，再在内存里比对，不改任何文件。
// 来源：Kiro（~/.kiro/sessions，IDE / CLI / KiroCrew 都写这里）、Codex（~/.codex/sessions）、Claude Code（~/.claude/projects），
// 再用对话跟进登记（~/Documents/个人工作台/data.json）里的对话标题帮着判断这个对话在做什么。

struct HistoryRun {
    var source: String          // Kiro / Codex / Claude Code
    var session: String
    var time: String            // ISO 时间
    var command: String         // AI 当时执行的整条命令
    var cwd: String             // 执行时所在目录（空 = 不知道）
    var note: String            // 这次调用的说明（Kiro 的 description）
    var dir: String = ""        // Kiro 会话目录（里面有 session.json）
}

struct HistoryHit {
    var command: String         // 填进命令框的命令（会变的部分已换成 "$P_参数名"）
    var cwd: String             // 执行目录
    var params: [ParamDraft]
    var count: Int              // 跑过几次
    var last: String            // 最近一次（MM-dd）
    var bySource: [String: Int]
    var shown: String           // 说明里给主人看的命令（脚本名或命令开头）
    var also: String = ""       // 另一个也像的命令（方便主人核对）
    var why: String {
        let src = bySource.sorted { $0.value > $1.value }
        let from = src.count == 1 ? "在 \(src[0].key) 历史里" : "在历史对话里（" + src.map { "\($0.key) \($0.value) 次" }.joined(separator: "、") + "）"
        let dir = cwd.isEmpty ? "" : "，执行目录 " + (cwd as NSString).lastPathComponent
        return "\(from)找到 \(count) 次让 AI 跑 \(shown)，最近一次 \(last)\(dir)" + (also.isEmpty ? "" : "；" + also)
    }
}

enum ActionHistory {
    /// 历史在哪：测试时可以换成临时目录
    struct Roots {
        var kiro = NSHomeDirectory() + "/.kiro/sessions"
        var codex = [NSHomeDirectory() + "/.codex/sessions", NSHomeDirectory() + "/.codex/archived_sessions"]
        var claude = NSHomeDirectory() + "/.claude/projects"
        var worktrack = NSHomeDirectory() + "/Documents/个人工作台/data.json"
    }

    // MARK: 入口

    /// 后台调用：找到返回命令，没有返回 nil
    static func find(_ ask: String, roots: Roots = Roots()) async -> HistoryHit? {
        let runs = await collect(roots)
        return await Task.detached(priority: .userInitiated) { match(ask, runs: runs, roots: roots) }.value
    }

    // MARK: 某几段对话里 AI 实际跑过的命令（固化时的第一手依据）

    /// sessions：Kiro 对话编号；没有就按原话（examples）在 Kiro 历史里找是哪几段对话。只读
    static func sessionCommands(sessions: [String], examples: [String], roots: Roots = Roots(), maxChars: Int = 8000) async -> String {
        let fm = FileManager.default
        var dirs: [String] = []
        let groups = (try? fm.contentsOfDirectory(atPath: roots.kiro)) ?? []
        for sid in sessions where !sid.isEmpty && !sid.contains("/") {
            for g in groups {
                let d = (roots.kiro as NSString).appendingPathComponent(g + "/" + sid)
                if fm.fileExists(atPath: d + "/messages.jsonl") { dirs.append(d) }
            }
        }
        if dirs.isEmpty {
            // 原话可能被 AI 截短过，只拿开头一截去找；只认主人发的话，不认后台任务读到的素材
            let keys = examples.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(14)) }.filter { $0.count >= 8 }
            if !keys.isEmpty {
                for (file, line) in await grepLines(roots.kiro, glob: "messages.jsonl", keys) {
                    guard line.contains("\"type\":\"user\""), !line.contains("【桌宠后台") else { continue }
                    let d = (file as NSString).deletingLastPathComponent
                    if !dirs.contains(d) { dirs.append(d) }
                }
                let mt: (String) -> Date = { ((try? fm.attributesOfItem(atPath: $0 + "/messages.jsonl"))?[.modificationDate] as? Date) ?? .distantPast }
                dirs = Array(dirs.sorted { mt($0) > mt($1) }.prefix(5))
            }
        }
        guard !dirs.isEmpty else { return "" }
        var runs: [HistoryRun] = []
        for d in dirs { runs += await kiroRuns(d) }
        runs.sort { $0.time < $1.time }
        var seen = Set<String>(), lines: [String] = []
        for r in runs {
            let c = r.command.trimmingCharacters(in: .whitespacesAndNewlines)
            if c.contains("worktrack") || c.contains("orchestration") || c.hasPrefix("cat ") || seen.contains(c) { continue }
            seen.insert(c)
            let one = String(c.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(300))
            lines.append("- " + (r.cwd.isEmpty ? "" : "[目录 \(r.cwd)] ") + one + (r.note.isEmpty ? "" : "（\(r.note.prefix(40))）"))
        }
        // 太长时留最后的（越往后越接近最后成功的做法）
        var out: [String] = [], total = 0
        for l in lines.reversed() { if total + l.count > maxChars { break }; out.insert(l, at: 0); total += l.count }
        return out.joined(separator: "\n")
    }

    // MARK: 读历史（只读）

    static func searchTool() -> (String, Bool)? {
        if let rg = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return (rg, true) }
        return FileManager.default.isExecutableFile(atPath: "/usr/bin/grep") ? ("/usr/bin/grep", false) : nil
    }

    /// 在 root 下名字符合 glob 的文件里找包含任一 pattern 的行：返回 (文件, 行)
    static func grepLines(_ root: String, glob: String, _ patterns: [String]) async -> [(String, Substring)] {
        guard FileManager.default.fileExists(atPath: root), let (exe, isRg) = searchTool() else { return [] }
        var args: [String]
        if isRg {
            args = ["--null", "--with-filename", "--no-line-number", "--no-messages", "--no-ignore", "--hidden", "-F", "-g", glob]
        } else {
            args = ["-r", "--null", "-H", "-F", "--include=\(glob)"]
        }
        for p in patterns { args += ["-e", p] }
        args.append(root)
        let o = await ActionProc.run(exe, args, cwd: NSHomeDirectory(), env: ActionProc.env(["LC_ALL": "C"]), timeout: 120)
        let text = String(decoding: o.out, as: UTF8.self)
        var out: [(String, Substring)] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let z = line.firstIndex(of: "\0") else { continue }
            out.append((String(line[..<z]), line[line.index(after: z)...]))
        }
        return out
    }

    static func json(_ s: Substring) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]
    }

    static func collect(_ r: Roots) async -> [HistoryRun] {
        async let k = kiroRuns(r.kiro)
        async let c = codexRuns(r.codex)
        async let cl = claudeRuns(r.claude)
        return await k + c + cl
    }

    static func kiroRuns(_ root: String) async -> [HistoryRun] {
        let lines = await grepLines(root, glob: "messages.jsonl", ["\"toolName\":\"execute_bash\"", "\"toolName\":\"runCommand\"", "\"toolName\":\"shell\""])
        return await Task.detached {
            var out: [HistoryRun] = []
            for (file, line) in lines {
                if line.contains("\"status\":\"denied\"") { continue }
                guard let d = json(line), let p = d["payload"] as? [String: Any], (p["type"] as? String) == "tool_call",
                      let a = p["args"] as? [String: Any], let cmd = a["command"] as? String, !cmd.isEmpty else { continue }
                let dir = (file as NSString).deletingLastPathComponent
                out.append(HistoryRun(source: "Kiro", session: (dir as NSString).lastPathComponent, time: (d["timestamp"] as? String) ?? "", command: cmd,
                                      cwd: (a["cwd"] as? String) ?? "", note: (a["description"] as? String) ?? "", dir: dir))
            }
            return out
        }.value
    }

    static func codexRuns(_ roots: [String]) async -> [HistoryRun] {
        var out: [HistoryRun] = []
        for root in roots {
            let lines = await grepLines(root, glob: "*.jsonl", ["\"name\":\"exec_command\"", "\"name\":\"shell\"", "\"name\":\"shell_command\""])
            out += await Task.detached {
                var o: [HistoryRun] = []
                for (file, line) in lines {
                    guard let d = json(line), let p = d["payload"] as? [String: Any], (p["type"] as? String) == "function_call",
                          let argStr = p["arguments"] as? String, let a = json(Substring(argStr)) else { continue }
                    var cmd = (a["cmd"] as? String) ?? (a["command"] as? String) ?? ""
                    if let arr = a["command"] as? [String] { cmd = arr.count >= 3 && ["-lc", "-c"].contains(arr[arr.count - 2]) ? arr.last! : arr.joined(separator: " ") }
                    guard !cmd.isEmpty else { continue }
                    o.append(HistoryRun(source: "Codex", session: (file as NSString).lastPathComponent, time: (d["timestamp"] as? String) ?? "", command: cmd,
                                        cwd: (a["workdir"] as? String) ?? "", note: ""))
                }
                return o
            }.value
        }
        return out
    }

    static func claudeRuns(_ root: String) async -> [HistoryRun] {
        let lines = await grepLines(root, glob: "*.jsonl", ["\"name\":\"Bash\""])
        return await Task.detached {
            var out: [HistoryRun] = []
            for (_, line) in lines {
                guard let d = json(line), let m = d["message"] as? [String: Any], let content = m["content"] as? [[String: Any]] else { continue }
                for c in content where (c["type"] as? String) == "tool_use" && (c["name"] as? String) == "Bash" {
                    guard let inp = c["input"] as? [String: Any], let cmd = inp["command"] as? String else { continue }
                    out.append(HistoryRun(source: "Claude Code", session: (d["sessionId"] as? String) ?? "", time: (d["timestamp"] as? String) ?? "",
                                          command: cmd, cwd: (d["cwd"] as? String) ?? "", note: (inp["description"] as? String) ?? ""))
                }
            }
            return out
        }.value
    }

    // MARK: 拆命令

    /// 一段命令：环境变量 + 单词（引号已去掉）
    struct Seg { var env: [(String, String)] = []; var words: [String] = []; var raw = "" }

    /// 按 && || ; | & 换行 和括号拆成几段（引号、$( ) 里面的不拆）；遇到 heredoc（<<）就到此为止，这一段算内联代码
    static func segments(_ s: String) -> [String] {
        var out: [String] = [], cur = ""
        var sq = false, dq = false, depth = 0, esc = false
        let chars = Array(s)
        var i = 0
        func flush() { let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = "" }
        while i < chars.count {
            let c = chars[i]
            if esc { cur.append(c); esc = false; i += 1; continue }
            if c == "\\" && !sq { if i + 1 < chars.count && chars[i + 1] == "\n" { i += 2; continue }; esc = true; cur.append(c); i += 1; continue }
            if sq { if c == "'" { sq = false }; cur.append(c); i += 1; continue }
            if dq {
                if c == "\"" { dq = false }
                else if c == "$" && i + 1 < chars.count && chars[i + 1] == "(" { depth += 1 }   // "$(...)" 里面不拆
                else if c == ")" && depth > 0 { depth -= 1 }
                cur.append(c); i += 1; continue
            }
            if c == "'" { sq = true; cur.append(c); i += 1; continue }
            if c == "\"" { dq = true; cur.append(c); i += 1; continue }
            if c == "$" && i + 1 < chars.count && chars[i + 1] == "(" { depth += 1; cur += "$("; i += 2; continue }
            if depth > 0 { if c == ")" { depth -= 1 } else if c == "(" { depth += 1 }; cur.append(c); i += 1; continue }
            if c == "<" && i + 1 < chars.count && chars[i + 1] == "<" && !(i + 2 < chars.count && chars[i + 2] == "<") {
                cur = "<<HEREDOC " + cur; flush(); return out
            }
            if c == "\n" || c == ";" || c == "(" || c == ")" || c == "{" || c == "}" { flush(); i += 1; continue }
            if c == "|" { flush(); i += (i + 1 < chars.count && chars[i + 1] == "|") ? 2 : 1; continue }
            if c == "&" {
                if i + 1 < chars.count && chars[i + 1] == "&" { flush(); i += 2; continue }
                let prev = i > 0 ? chars[i - 1] : " ", next = i + 1 < chars.count ? chars[i + 1] : " "
                if prev == ">" || next == ">" { cur.append(c); i += 1; continue }   // 2>&1、&>
                flush(); i += 1; continue
            }
            cur.append(c); i += 1
        }
        flush()
        return out
    }

    /// 按空格切单词，去掉引号
    static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = "", sq = false, dq = false, esc = false, has = false
        for c in s {
            if esc { cur.append(c); esc = false; continue }
            if c == "\\" && !sq { esc = true; has = true; continue }
            if sq { if c == "'" { sq = false } else { cur.append(c) }; continue }
            if dq { if c == "\"" { dq = false } else { cur.append(c) }; continue }
            if c == "'" { sq = true; has = true; continue }
            if c == "\"" { dq = true; has = true; continue }
            if c == " " || c == "\t" { if has || !cur.isEmpty { out.append(cur) }; cur = ""; has = false; continue }
            cur.append(c); has = true
        }
        if has || !cur.isEmpty { out.append(cur) }
        return out
    }

    static func parseSeg(_ raw: String) -> Seg {
        var s = Seg(raw: raw)
        var w = words(raw)
        // 去掉输出重定向
        var keep: [String] = []
        var k = 0
        while k < w.count {
            let t = w[k]
            if t.range(of: "^[0-9&]?>{1,2}(&[0-9])?$|^<$", options: .regularExpression) != nil { k += 2; continue }   // > file、2> file、&> file
            if t.range(of: "^[0-9&]?>{1,2}|^<[^<]", options: .regularExpression) != nil { k += 1; continue }        // >file、2>&1、2>/dev/null
            keep.append(t); k += 1
        }
        w = keep
        // 前面的环境变量和 nohup / time / timeout 之类
        while let f = w.first {
            if f.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
                let eq = f.firstIndex(of: "=")!
                s.env.append((String(f[..<eq]), String(f[f.index(after: eq)...]))); w.removeFirst(); continue
            }
            if ["nohup", "time", "exec", "command", "env", "caffeinate"].contains(f) { w.removeFirst(); continue }
            if ["timeout", "gtimeout"].contains(f) { w.removeFirst(); if let n = w.first, n.range(of: "^[0-9.]+[smh]?$", options: .regularExpression) != nil { w.removeFirst() }; continue }
            break
        }
        s.words = w
        return s
    }

    /// 只是看看、找找、整理文件的命令：不算「跑脚本」
    static let lookOnly: Set<String> = [
        "ls", "cat", "head", "tail", "less", "more", "grep", "rg", "egrep", "sed", "awk", "find", "fd", "wc", "echo", "printf", "pwd", "which", "type",
        "sleep", "mkdir", "test", "[", "[[", "true", "false", ":", "ps", "pgrep", "lsof", "du", "df", "stat", "file", "diff", "cmp", "jq", "date",
        "export", "set", "unset", "chmod", "chown", "rm", "cp", "mv", "touch", "ln", "kill", "pkill", "killall", "open", "tree", "sort", "uniq",
        "cut", "tr", "xargs", "basename", "dirname", "realpath", "readlink", "md5", "shasum", "plutil", "defaults", "mdfind", "say", "pbcopy",
        "pbpaste", "osascript", "tee", "wait", "trap", "local", "return", "exit", "read", "for", "while", "if", "then", "else", "fi", "do", "done",
        "case", "esac", "function", "uuidgen", "mktemp", "nl", "column", "strings", "hexdump", "xxd", "base64", "fold", "id", "whoami", "uname",
        "hostname", "sw_vers", "sysctl", "vm_stat", "top", "launchctl", "codesign", "spctl", "xattr", "unzip", "zip", "tar", "curl", "wget",
        "orca", "kiro-cli", "worktrack", "sqlite3", "psql", "redis-cli", "docker", "gh", "glab", "cd", "pushd", "popd", "source", ".",
    ]
    static let gitLook: Set<String> = ["status", "log", "diff", "show", "branch", "rev-parse", "fetch", "remote", "ls-files", "grep", "blame",
                                       "stash", "worktree", "config", "describe", "rev-list", "merge-base", "cat-file", "ls-remote", "shortlog",
                                       "check-ignore", "for-each-ref", "reflog", "-C", "--no-pager", "add", "restore", "checkout", "switch", "reset", "clean", "apply"]
    static let interpreters: Set<String> = ["bash", "sh", "zsh", "python", "python3", "node", "ruby", "perl", "bun", "deno", "swift", "php", "tsx"]

    /// 一次执行的核心：真正在跑的那一段（脚本或命令），以及当时的目录
    struct Core { var key: String; var seg: Seg; var cwd: String; var script: String?; var scriptAt: Int }

    static func core(_ r: HistoryRun) -> Core? {
        var cwd = r.cwd
        for raw in segments(r.command) {
            if raw.hasPrefix("<<HEREDOC") { return nil }
            let s = parseSeg(raw)
            guard let w0 = s.words.first else { continue }
            if w0 == "cd" || w0 == "pushd" {
                let t = s.words.count > 1 ? s.words[1] : "~"
                if t.contains("$") || t == "-" { cwd = "" }
                else { let e = ActionGen.expand(t); cwd = e.hasPrefix("/") ? e : (cwd.isEmpty ? "" : (cwd as NSString).appendingPathComponent(e)) }
                continue
            }
            // 用完整路径调用的也算（/Applications/Orca.app/.../bin/orca）
            // 参数里塞了一大段代码（node x.mjs '(async()=>{…})()'）：是在临时调试，不是固定命令
            if s.words.contains(where: { $0.count > 150 }) { return nil }
            if lookOnly.contains(w0) || lookOnly.contains((w0 as NSString).lastPathComponent) || w0.hasPrefix("-") || w0.contains("=") { continue }
            if w0 == "git", let sub = s.words.dropFirst().first(where: { !$0.hasPrefix("-") }), gitLook.contains(sub) || s.words.count < 2 { continue }
            if w0 == "git" && s.words.count >= 2 && s.words[1] == "-C" { continue }
            // 找脚本：./x.sh、/path/x.py，或 bash x.sh / python3 x.py
            var at = -1
            if isScriptWord(w0) { at = 0 }
            else if interpreters.contains((w0 as NSString).lastPathComponent) {
                var j = 1
                while j < s.words.count, s.words[j].hasPrefix("-") {
                    if ["-c", "-e", "-", "-n", "-m", "--eval", "-p"].contains(s.words[j]) { j = -1; break }   // 内联代码 / 语法检查 / 模块
                    j += 1
                }
                if j < 0 { continue }
                if j < s.words.count, isScriptWord(s.words[j]) || s.words[j].contains(".") { at = j } else if j >= s.words.count { continue }
            }
            if at >= 0 {
                let p = s.words[at]
                if p.contains("$") { continue }   // 临时目录里的脚本
                let e = ActionGen.expand(p)
                let abs = e.hasPrefix("/") ? e : (cwd.isEmpty ? "?/" + e : ((cwd as NSString).appendingPathComponent(e) as NSString).standardizingPath)
                if abs.hasPrefix("/tmp/") || abs.hasPrefix("/private/") || abs.contains("/T/") { continue }
                return Core(key: "script:" + abs, seg: s, cwd: cwd, script: abs, scriptAt: at)
            }
            // 普通命令：前三个不是参数的词 + 目录
            let head = [w0] + s.words.dropFirst().filter { !$0.hasPrefix("-") && !$0.contains("/") && !$0.contains("$") }.prefix(2)
            if s.words.contains(where: { $0.contains("$") }) && !s.words.contains(where: { $0.contains("$P_") }) { continue }
            return Core(key: "cmd:" + cwd + "|" + head.joined(separator: " "), seg: s, cwd: cwd, script: nil, scriptAt: -1)
        }
        return nil
    }

    static func isScriptWord(_ w: String) -> Bool {
        let ext = (w as NSString).pathExtension.lowercased()
        if ActionGen.scriptExts.contains(ext) && !w.hasPrefix("-") { return true }
        return w.hasPrefix("./") || ((w.hasPrefix("/") || w.hasPrefix("~/")) && !w.hasSuffix("/") && FileManager.default.isExecutableFile(atPath: ActionGen.expand(w)))
    }

    // MARK: 描述和对话对不对得上

    static let stopWords = ["帮我", "请你", "麻烦", "一下", "每次", "每天", "每周", "直接", "这个", "那个", "一个", "给我", "然后", "并且", "的话",
                            "执行", "运行", "脚本", "命令", "分支", "版本", "环境", "目录", "用", "的", "跑", "把", "在", "再", "了", "和", "请", "我", "你", "下", "并", "到", "是", "要"]
    static let asciiStop: Set<String> = ["the", "and", "for", "run", "to", "of", "a", "an", "in", "on", "with", "sh", "py"]

    struct Terms { var grams: Set<String>; var ascii: Set<String>; var values: [String] }

    static func terms(_ ask: String) -> Terms {
        var t = ask
        for w in stopWords.sorted(by: { $0.count > $1.count }) { t = t.replacingOccurrences(of: w, with: " ") }
        var grams = Set<String>(), ascii = Set<String>(), values: [String] = []
        var run: [Character] = []
        func endRun() { if run.count >= 2 { for i in 0..<(run.count - 1) { grams.insert(String(run[i...i + 1])) } }; run = [] }
        var word = ""
        func endWord() {
            let w = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;'\"`()[]"))
            if w.count >= 2, !asciiStop.contains(w.lowercased()) {
                ascii.insert(w.lowercased()); values.append(w)
                for part in w.lowercased().split(whereSeparator: { "_-/.".contains($0) }) where part.count >= 3 && !asciiStop.contains(String(part)) { ascii.insert(String(part)) }
            }
            word = ""
        }
        for c in t {
            if ActionGen.isCJK(c) { endWord(); if "，。、；：！？（）「」".contains(c) { endRun() } else { run.append(c) } }
            else if c == " " || c == "\n" || c == "\t" { endWord(); endRun() }
            else { endRun(); word.append(c) }
        }
        endWord(); endRun()
        return Terms(grams: grams, ascii: ascii, values: values)
    }

    /// 0~1.5 左右：中文两字词对上的比例 + 英文词对上的比例的一半
    static func score(_ t: Terms, _ ctx: String) -> (Double, Int) {
        let low = ctx.lowercased()
        let g = t.grams.filter { low.contains($0) }.count
        let a = t.ascii.filter { low.contains($0) }.count
        let gs = t.grams.isEmpty ? 0 : Double(g) / Double(t.grams.count)
        let as_ = t.ascii.isEmpty ? 0 : Double(a) / Double(t.ascii.count)
        return (gs + 0.5 * as_, g + a)
    }

    /// 脚本开头的注释（说明这个脚本干什么、有哪些环境变量）
    static func scriptHeader(_ path: String) -> String {
        guard let h = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? h.close() }
        let d = (try? h.read(upToCount: 3000)) ?? Data()
        return String(decoding: d, as: UTF8.self).split(separator: "\n").prefix(40).filter { $0.hasPrefix("#") }.joined(separator: "\n")
    }

    /// 对话本身的背景：Kiro 对话的标题和工作区、对话跟进登记里的标题
    final class Contexts {
        let roots: Roots
        var cache: [String: String] = [:]
        var tracked: [String: String] = [:]
        init(_ r: Roots) {
            roots = r
            if let d = try? Data(contentsOf: URL(fileURLWithPath: r.worktrack)),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let convs = o["conversations"] as? [[String: Any]] {
                for c in convs {
                    guard let s = c["session"] as? String else { continue }
                    tracked[s] = [c["title"], c["item"], c["work"], c["testWhat"]].compactMap { $0 as? String }.joined(separator: " ")
                }
            }
        }
        func of(_ r: HistoryRun) -> String {
            let key = r.source + "|" + r.session
            if let c = cache[key] { return c }
            var parts: [String] = [tracked[r.session] ?? ""]
            if r.source == "Kiro", !r.dir.isEmpty,
               let d = FileManager.default.contents(atPath: r.dir + "/session.json"), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                parts.append((o["title"] as? String) ?? "")
                parts += (o["workspacePaths"] as? [String]) ?? []
            }
            let c = parts.joined(separator: " ")
            cache[key] = c
            return c
        }
    }

    // MARK: 比对

    struct Occ { var run: HistoryRun; var core: Core; var score: Double }

    static func match(_ ask: String, runs: [HistoryRun], roots: Roots) -> HistoryHit? {
        let t = terms(ask)
        guard !t.grams.isEmpty || !t.ascii.isEmpty else { return nil }
        let ctx = Contexts(roots)
        var headers: [String: String] = [:]
        var groups: [String: [Occ]] = [:]
        for r in runs {
            guard let c = core(r) else { continue }
            // 很长的参数是消息正文、提示词这类内容，不是在说这条命令干什么，不拿来对
            let cmdText = c.seg.words.filter { $0.count <= 80 }.joined(separator: " ")
            var parts = [cmdText, c.cwd, r.cwd, r.note]
            if let sp = c.script {
                if headers[sp] == nil { headers[sp] = scriptHeader(sp) }
                parts.append(headers[sp]!)
            }
            let base = parts.joined(separator: " ")
            // 先只看命令本身；对不上再加上对话背景（读 session.json 比较慢）
            var (sc, n) = score(t, base)
            // 命令、目录、脚本说明里一个词都对不上，只靠对话标题对上的（那个对话在聊这件事，跑的却是别的命令），不算
            guard n >= 1 else { continue }
            if sc < 0.6 { (sc, n) = score(t, base + " " + ctx.of(r)) }
            let need = t.grams.isEmpty ? 0.25 : 0.6
            guard sc >= need, n >= 2 || (t.grams.count + t.ascii.count) <= 2 && n >= 1 else { continue }
            // 描述说 feature_dev，脚本却写死了 feature_sit：不是这个
            if conflicts(t, base) { sc -= 0.6 }
            // 动作对不对得上：描述说「推送」，命令是 git push 加分；命令是 release（发布）减分。只看命令、脚本说明和这次调用的说明，不看目录
            sc += verbFit(ask, ([cmdText, r.note] + (c.script.map { [headers[$0] ?? ""] } ?? [])).joined(separator: " "))
            // 扣完分（动作对不上、分支对不上）够不上门槛的，不算对上
            guard sc >= need else { continue }
            groups[c.key, default: []].append(Occ(run: r, core: c, score: sc + (c.script != nil ? 0.1 : 0)))
        }
        // 同一个对话里几分钟内重复跑的（失败重试）算一次
        var ranked: [(String, [Occ], Double)] = []
        for (k, occs) in groups {
            let sorted = occs.sorted { $0.run.time < $1.run.time }
            var kept: [Occ] = []
            for o in sorted {
                if let p = kept.last, p.run.session == o.run.session, let a = iso(p.run.time), let b = iso(o.run.time), b.timeIntervalSince(a) < 300 { kept[kept.count - 1] = o; continue }
                kept.append(o)
            }
            guard kept.count >= 2 else { continue }
            ranked.append((k, kept, kept.map { $0.score }.max() ?? 0))
        }
        ranked.sort { a, b in
            let sa = (a.2 * 10).rounded(), sb = (b.2 * 10).rounded()
            return sa != sb ? sa > sb : (a.1.count != b.1.count ? a.1.count > b.1.count : (a.1.last?.run.time ?? "") > (b.1.last?.run.time ?? ""))
        }
        guard let best = ranked.first else { return nil }
        var hit = build(best.1, ask: ask, terms: t, header: best.1.last?.core.script.flatMap { headers[$0] } ?? "")
        // 同一个目录里另一个也常跑的脚本（比如通用版和专用版），写进说明方便主人核对
        if let sp = best.1.last?.core.script,
           let o = ranked.dropFirst().first(where: { g in g.1.last?.core.script.map { ($0 as NSString).deletingLastPathComponent == (sp as NSString).deletingLastPathComponent } ?? false }) {
            hit.also = "同目录的 \(display(o.1.last!.core)) 也跑过 \(o.1.count) 次"
        }
        return hit
    }

    static let verbs = ["统计", "推送", "提交", "发布", "部署", "上线", "打包", "构建", "编译", "测试", "清理", "同步", "安装", "上传", "下载", "备份", "重启", "启动", "停止", "迁移", "导出", "导入"]
    static let verbWords: [(String, String)] = [
        ("push", "推送"), ("commit", "提交"), ("count", "统计"), ("stats", "统计"), ("shortlog", "统计"), ("deploy", "部署 发布 上线"), ("release", "发布"), ("publish", "发布"), ("build", "构建 打包 编译"),
        ("pack", "打包"), ("dist", "打包"), ("compile", "编译"), ("test", "测试"), ("clean", "清理"), ("sync", "同步"), ("rsync", "同步"),
        ("install", "安装"), ("upload", "上传"), ("download", "下载"), ("backup", "备份"), ("restart", "重启"), ("start", "启动"), ("stop", "停止"),
        ("migrate", "迁移"), ("export", "导出"), ("import", "导入"),
    ]

    /// 只看描述里最先出现的那个动作（「统计…的提交」要的是统计，「提交」只是统计的对象）
    static let lookVerbs = ["看一下", "看看", "看下", "查看", "查一下", "查查", "检查", "有没有", "列出", "找出"]

    /// 词在描述里第一次「肯定地」出现的位置：前面紧挨着 没 / 未 / 不 的（没推送的提交）不算
    static func firstPos(_ ask: String, _ w: String) -> String.Index? {
        var from = ask.startIndex
        while let r = ask.range(of: w, range: from..<ask.endIndex) {
            let prev = r.lowerBound > ask.startIndex ? ask[ask.index(before: r.lowerBound)] : " "
            if !"没未不".contains(prev) { return r.lowerBound }
            from = r.upperBound
        }
        return nil
    }

    static func verbFit(_ ask: String, _ spec: String) -> Double {
        let low = spec.lowercased()
        let text = spec + " " + verbWords.filter { low.contains($0.0) }.map { $0.1 }.joined(separator: " ")
        let v = verbs.compactMap { w in firstPos(ask, w).map { (w, $0) } }.min(by: { $0.1 < $1.1 })
        // 只是要看一看（「看一下有没有没推送的提交」）：命令却在推送、发布、启动……基本不是它
        if let l = lookVerbs.compactMap({ ask.range(of: $0)?.lowerBound }).min(), v == nil || l < v!.1 {
            return verbs.contains(where: { $0 != "统计" && text.contains($0) }) ? -0.6 : 0
        }
        guard let want = v?.0 else { return 0 }
        if text.contains(want) { return 0.3 }
        // 命令明显是在做另一件事：基本不是它；看不出在做什么，也稍微减分
        return verbs.contains(where: { text.contains($0) }) ? -0.6 : -0.2
    }

    /// 描述里的分支 / 版本值（feature_dev），在命令或脚本说明里出现的却是同类的另一个值（feature_sit），且没出现描述里的值
    static func conflicts(_ t: Terms, _ ctx: String) -> Bool {
        let low = ctx.lowercased()
        for v in t.values.map({ $0.lowercased() }) where kind(v) == "branch" {
            guard !low.contains(v), let sep = v.firstIndex(where: { "_/-".contains($0) }) else { continue }
            let prefix = String(v[...sep])
            guard let re = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: prefix) + "([a-z0-9]+)") else { continue }
            let ns = low as NSString
            for m in re.matches(in: low, range: NSRange(location: 0, length: ns.length)) {
                let other = ns.substring(with: m.range(at: 1))
                if other.range(of: "^(x{2,}|y{2,}|z{2,}|name|branch)$", options: .regularExpression) == nil { return true }   // feature_xxx 是用法示例，不算
            }
        }
        return false
    }

    static func iso(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    static func display(_ c: Core) -> String {
        if let s = c.script { return (s as NSString).lastPathComponent }
        return String(c.seg.words.prefix(3).joined(separator: " ").prefix(30))
    }

    /// 值长什么样：分支 / 数字 / 版本 / 路径 / 其他
    static func kind(_ v: String) -> String {
        if v.range(of: "^[0-9]+$", options: .regularExpression) != nil { return "number" }
        if v.range(of: "^v?[0-9]+(\\.[0-9]+)+", options: .regularExpression) != nil { return "version" }
        if v.hasPrefix("/") || v.hasPrefix("~/") || v.hasPrefix("./") { return "path" }
        if v.range(of: "^(feature|release|hotfix|bugfix|dev|master|main)([_/-].*)?$", options: [.regularExpression, .caseInsensitive]) != nil || v.contains("/") { return "branch" }
        return "text"
    }

    static let kindKey: [String: (String, String)] = ["number": ("n", "数量"), "version": ("version", "版本"), "path": ("dir", "目录"), "branch": ("branch", "分支"), "text": ("arg", "参数")]

    static func q(_ w: String) -> String {
        if w.contains("$P_") { return w }
        if w.isEmpty { return "''" }
        if w.range(of: "^[A-Za-z0-9_./~:=@%+,-]+$", options: .regularExpression) != nil { return w }
        return "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 用几次的命令拼出模板：每次都一样的照抄，每次不同的换成参数
    static func build(_ occs: [Occ], ask: String, terms t: Terms, header: String) -> HistoryHit {
        let last = occs.last!
        let words = last.core.seg.words
        var params: [ParamDraft] = []
        var outWords = words
        let same = occs.filter { $0.core.seg.words.count == words.count }
        let askVals = t.values
        func defaultFor(_ k: String, latest: String, others: [String]) -> String {
            // 描述里有同一类的值（分支、版本、数字、路径），就用描述里的；没有用最近一次的
            if k != "text", let v = askVals.first(where: { kind($0) == k }) { return v }
            if let v = askVals.first(where: { others.contains($0) }) { return v }
            return latest
        }
        func addParam(_ k: String, _ label: String, _ dv: String) -> String {
            let key = ActionGen.uniqueKey(k, params)
            params.append(ParamDraft(key: key, label: label, kind: k == "dir" ? "folder" : "text", defaultValue: dv))
            return key
        }
        // 参数位置：脚本名之后（普通命令从第二个词起）
        let from = last.core.scriptAt >= 0 ? last.core.scriptAt + 1 : 1
        if same.count >= 2 {
            for i in from..<words.count {
                let vals = same.map { $0.core.seg.words[i] }
                guard Set(vals).count > 1 else { continue }
                let k = kind(words[i])
                var (key, label) = kindKey[k]!
                if i > 0, words[i - 1].hasPrefix("--") { key = String(words[i - 1].dropFirst(2)).replacingOccurrences(of: "-", with: "_"); label = ActionGen.flagLabels[key] ?? label }
                let name = addParam(key, label, defaultFor(k, latest: words[i], others: vals))
                outWords[i] = "\"$P_\(name)\""
            }
        }
        // 环境变量：至少一半次数里都有的才留下；值会变的换成参数
        var env: [String] = []
        for (n, v) in last.core.seg.env {
            let seen = occs.compactMap { o in o.core.seg.env.first { $0.0 == n }?.1 }
            guard seen.count * 2 >= occs.count else { continue }
            if Set(seen).count > 1 {
                let k = kind(v)
                let name = addParam(n.lowercased().contains("branch") ? "branch" : n.lowercased(), kindKey[k]!.1, defaultFor(k, latest: v, others: seen))
                env.append("\(n)=\"$P_\(name)\"")
            } else { env.append("\(n)=\(q(v))") }
        }
        // 描述里说了分支（如 feature_sit），脚本说明里写了 XXX_BRANCH=…，而脚本本身不是专门打这个分支的：加一个分支参数
        if !params.contains(where: { $0.key.hasPrefix("branch") }), ask.contains("分支") || ask.lowercased().contains("branch"),
           let br = askVals.first(where: { kind($0) == "branch" }), !header.lowercased().contains(br.lowercased()),
           !words.joined(separator: " ").lowercased().contains(br.lowercased()),
           let r = header.range(of: "\\b([A-Z_]*BRANCH)=", options: .regularExpression) {
            let n = String(header[r].dropLast())
            if !env.contains(where: { $0.hasPrefix(n + "=") }) {
                let name = addParam("branch", "分支", br)
                env.append("\(n)=\"$P_\(name)\"")
            }
        }
        // 执行目录：用得最多的那个
        let dirs = occs.map { $0.core.cwd }.filter { !$0.isEmpty }
        let cwd = Dictionary(grouping: dirs, by: { $0 }).max { a, b in a.value.count != b.value.count ? a.value.count < b.value.count : a.key < b.key }?.key ?? ""
        // 脚本：执行目录就是脚本所在目录时写 ./x.sh
        if let sp = last.core.script, last.core.scriptAt >= 0 {
            let w = words[last.core.scriptAt]
            if !cwd.isEmpty && (sp as NSString).deletingLastPathComponent == cwd { outWords[last.core.scriptAt] = "./" + (sp as NSString).lastPathComponent }
            else if !w.hasPrefix("/") && !w.hasPrefix("~") { outWords[last.core.scriptAt] = sp }
        }
        let cmd = (env + outWords.map { q($0) }).joined(separator: " ")
        var src: [String: Int] = [:]
        for o in occs { src[o.run.source, default: 0] += 1 }
        let lastDay: String = {
            guard let d = iso(last.run.time) else { return String(last.run.time.prefix(10)) }
            let f = DateFormatter(); f.dateFormat = "MM-dd"; return f.string(from: d)
        }()
        return HistoryHit(command: cmd, cwd: cwd, params: params, count: occs.count, last: lastDay, bySource: src, shown: display(last.core))
    }
}
