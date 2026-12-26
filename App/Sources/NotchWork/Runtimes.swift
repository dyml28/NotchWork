import Foundation

// MARK: - 统一找命令
// 桌宠是图形界面应用，拿不到终端里的 PATH。所以找命令一律走这里：先看常见安装目录，再看登录 shell 的 PATH。
// 登录 shell 的 PATH 启动时在后台问一次（最多等 6 秒），结果记在本机设置里，下次启动先用旧的。
// 结果有缓存；装完、更新完工具后调 refresh() 重新找。

enum ToolFinder {
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]
    private static var misses: Set<String> = []
    private static var shellDirs: [String] = UserDefaults.standard.stringArray(forKey: "loginShellPath") ?? []
    /// 装工具时记下的目录（比如 npm 的全局目录不在常见位置时）
    private static var remembered: [String] = UserDefaults.standard.stringArray(forKey: "extraToolDirs") ?? []
    /// 测试用：额外的目录，排在最前面；only 时只找这些目录
    private static var extra: [String] = []
    private static var only = false

    static func setTestDirs(_ d: [String], only o: Bool = false) { lock.lock(); extra = d; only = o; cache = [:]; misses = []; lock.unlock() }
    /// 测试时只找给定的目录（别处的兜底位置也别看）
    static var isolated: Bool { lock.lock(); defer { lock.unlock() }; return only }

    /// 常见的安装目录（顺序就是优先级）
    static var commonDirs: [String] {
        let h = NSHomeDirectory()
        var d = ["\(h)/.local/bin", "\(h)/.hermes/node/bin", "/opt/homebrew/bin", "/usr/local/bin",
                 "\(h)/.npm-global/bin", "\(h)/.bun/bin", "\(h)/.volta/bin", "\(h)/bin"]
        // nvm：版本号大的在前
        let nvm = "\(h)/.nvm/versions/node"
        let vs = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        d += vs.map { "\(nvm)/\($0)/bin" }
        d += ["\(h)/.fnm/aliases/default/bin", "\(h)/Library/pnpm", "/usr/bin", "/bin"]
        return d
    }

    /// 所有要找的目录：测试目录 + 常见目录 + 登录 shell 的 PATH，去重
    static var dirs: [String] {
        lock.lock(); let e = extra, s = shellDirs, o = only, m = remembered; lock.unlock()
        if o { return e }
        var seen = Set<String>(), out: [String] = []
        for d in e + commonDirs + m + s where !d.isEmpty && seen.insert(d).inserted { out.append(d) }
        return out
    }

    /// 找一个命令，找不到返回 nil
    static func find(_ name: String) -> String? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        lock.lock()
        if let c = cache[name] { lock.unlock(); if FileManager.default.isExecutableFile(atPath: c) { return c }; lock.lock(); cache[name] = nil }
        else if misses.contains(name) { lock.unlock(); return nil }
        lock.unlock()
        let hit = dirs.lazy.map { ($0 as NSString).appendingPathComponent(name) }.first { FileManager.default.isExecutableFile(atPath: $0) }
        lock.lock()
        if let hit { cache[name] = hit } else { misses.insert(name) }
        lock.unlock()
        return hit
    }

    /// 给子进程用的 PATH：要找的目录全放进去（first 排最前，比如 node 脚本自己所在的目录）
    static func pathValue(first: [String] = [], base: String? = ProcessInfo.processInfo.environment["PATH"]) -> String {
        var seen = Set<String>(), out: [String] = []
        for d in first + dirs + (base ?? "").split(separator: ":").map(String.init) where !d.isEmpty && seen.insert(d).inserted { out.append(d) }
        return out.joined(separator: ":")
    }

    /// 清掉缓存，重新问登录 shell 的 PATH（会等几秒，别在主线程调）
    static func refresh() {
        let s = loginShellPath()
        lock.lock()
        if !s.isEmpty { shellDirs = s }
        cache = [:]; misses = []
        lock.unlock()
        if !s.isEmpty { UserDefaults.standard.set(s, forKey: "loginShellPath") }
    }

    /// 记住一个装工具的目录，以后也在这里找
    static func remember(_ dir: String) {
        lock.lock()
        let isNew = !remembered.contains(dir)
        if isNew { remembered.append(dir) }
        let all = remembered
        cache = [:]; misses = []
        lock.unlock()
        if isNew { UserDefaults.standard.set(all, forKey: "extraToolDirs") }
    }

    /// 只清缓存，不问登录 shell（装完工具后马上重新检测用）
    static func clearCache() { lock.lock(); cache = [:]; misses = []; lock.unlock() }

    /// 启动时在后台问一次登录 shell 的 PATH
    static func warmUp(done: @escaping @Sendable () -> Void = {}) {
        DispatchQueue.global(qos: .utility).async { refresh(); done() }
    }

    /// 问登录 shell（交互 + 登录，能读到 .zshrc 里加的 PATH）；超时或失败返回空
    static func loginShellPath() -> [String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { ["/bin/zsh", "/bin/bash"].contains($0) ? $0 : nil } ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-ilc", "printf '__NWPATH__%s__NWPATH__' \"$PATH\""]
        p.standardInput = FileHandle.nullDevice
        let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); killer.cancel()
        let s = String(decoding: d, as: UTF8.self)
        guard let a = s.range(of: "__NWPATH__"), let b = s.range(of: "__NWPATH__", range: a.upperBound..<s.endIndex) else { return [] }
        return s[a.upperBound..<b.lowerBound].split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    /// 跑 `命令 --version` 拿第一行里的版本号（最多等 10 秒）
    static func version(_ exe: String, _ args: [String] = ["--version"]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = pathValue(first: [(exe as NSString).deletingLastPathComponent])
        env["NO_COLOR"] = "1"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let o = Pipe(); p.standardOutput = o; p.standardError = o
        guard (try? p.run()) != nil else { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: killer)
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit(); killer.cancel()
        return pickVersion(String(decoding: d, as: UTF8.self))
    }

    /// 从输出里挑出像版本号的那段（1.2.3 这样）
    static func pickVersion(_ s: String) -> String? {
        let clean = AI.clean(s)
        if let r = clean.range(of: "[0-9]+\\.[0-9]+(\\.[0-9]+)?([-.][0-9A-Za-z]+)*", options: .regularExpression) { return String(clean[r]) }
        return nil
    }

    /// 顺着软链接找到真正的文件
    static func realPath(_ p: String) -> String { (p as NSString).resolvingSymlinksInPath }

    /// 装在某个 npm 全局目录里的话，返回那个目录（<前缀>/lib/node_modules/... → <前缀>）
    static func npmPrefix(of exe: String) -> String? {
        let r = realPath(exe)
        guard let x = r.range(of: "/lib/node_modules/") else { return nil }
        return String(r[r.startIndex..<x.lowerBound])
    }
}

// MARK: - AI 运行环境
// 只支持这五种 AI：Kiro、灵基、Claude Code、Codex、ZCode（主人 2026-12 定的，别的要用时再加）。
// 每种都能做「一次性问答」（后台跑、不交互、拿回一段文字）；原生支持 ACP 的（Kiro、灵基）还能接进「助手」页签。
// 参数依据（2026-12 核对）：kiro-cli 3.10、lingee-cli 0.2.5、claude 2.1 看本机 --help 并实跑；codex 本机没装，照官方文档写。

enum AIRuntime: String, CaseIterable, Codable, Identifiable, Sendable {
    case kiro, lingee, claude, codex, zcode
    var id: String { rawValue }

    var label: String {
        switch self {
        case .kiro: "Kiro"
        case .lingee: "灵基"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .zcode: "ZCode"
        }
    }

    /// 命令名
    var cli: String {
        switch self {
        case .kiro: "kiro-cli"
        case .lingee: "lingee-cli"
        case .zcode: "zcode"
        default: rawValue
        }
    }

    /// 没登录时提示在终端跑什么
    var loginHint: String {
        switch self {
        case .kiro: "kiro-cli login"
        case .lingee: "lingee-cli login"
        case .claude: "claude（进去后输入 /login）"
        case .codex: "codex login"
        case .zcode: "打开 ZCode.app 登录"
        }
    }

    /// 原生支持 ACP 时，启动 ACP 的参数
    var acpArgs: [String]? {
        switch self {
        case .kiro: ["acp"]
        case .lingee: ["acp", "--hide-thinking"]
        case .claude, .codex, .zcode: nil
        }
    }

    /// 只读的工具（Kiro 的工具名，动作卡里也用这套名字）
    static let readTools: Set<String> = ["fs_read", "grep", "glob", "web_search", "web_fetch"]

    /// 灵基客户端自带的程序（找不到 lingee-cli 时兜底）
    static var lingeeAppBins: [String] {
        ["金蝶灵基.app", "金蝶灵基Beta.app", "Kingdee Lingee Beta.app", "金蝶灵基Devops.app"]
            .map { appsRoot + "/" + $0 + "/Contents/Resources/bin/lingeebuild" }
    }
    /// 应用目录（测试时换成临时目录）
    static var appsRoot = "/Applications"
    /// 图形应用不经过 .zshrc 的 lingee-cli 函数。仅在启动正式 CLI 时按需补令牌，
    /// 不修改工作台的进程环境，不把令牌传给其他运行时、客户端兜底程序或测试替身。
    func launchEnvironment(_ exe: String, fallback: Bool = false) -> [String: String] {
        var env = ActionProc.env(forExe: exe)
        if self == .lingee, !fallback, !ToolFinder.isolated {
            Self.applyLingeeToken(to: &env, home: FileManager.default.homeDirectoryForCurrentUser)
        }
        return env
    }

    static func applyLingeeToken(to env: inout [String: String], home: URL) {
        let cli = home.appendingPathComponent(".lingee/cli")
        let fm = FileManager.default
        guard (env["LINGEE_HOME"] ?? "").isEmpty, (env["LINGEE_TOKEN"] ?? "").isEmpty,
              (env["LINGEE_BASE_URL"] ?? "").isEmpty,
              !fm.fileExists(atPath: cli.appendingPathComponent("credentials.json").path) else { return }
        // 自定义平台不能收到生产令牌。
        let settings = cli.appendingPathComponent("settings.json")
        if fm.fileExists(atPath: settings.path) {
            guard let data = try? Data(contentsOf: settings),
                  let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let login = config["login"] as? [String: Any]
            if let url = login?["baseUrl"] as? String, !url.isEmpty,
               url != "https://app.lingee.com", url != "https://app.lingee.com/" { return }
        }
        let file = home.appendingPathComponent(".lingee-envs/prod/cli/token")
        guard let token = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty, !token.contains(where: { $0.isWhitespace || $0 == "\0" }) else { return }
        env["LINGEE_TOKEN"] = token
    }

    static var zcodeApp: String { appsRoot + "/ZCode.app" }

    struct Resolved: Sendable {
        var exe: String
        /// 放在参数最前面的（ZCode 是 node + 脚本）
        var pre: [String] = []
        /// 界面上显示的位置
        var shown: String
        /// 用的是兜底程序（灵基或 ChatGPT 客户端自带的）
        var fallback = false
    }

    /// 桌宠要用它时找命令：没装、或在设置里关掉了都返回 nil（关掉的桌宠完全不用）
    func resolve() -> Resolved? {
        guard let r = resolveRaw(), ToolSwitch.allowed(toolId) else { return nil }
        return r
    }

    /// 找到本机的命令，不看开关（设置页显示装没装、检测结果对位置用）；没装返回 nil。不做耗时的事（ZCode 的准备放在真正跑的时候）
    func resolveRaw() -> Resolved? {
        switch self {
        case .lingee:
            if let p = ToolFinder.find("lingee-cli") { return Resolved(exe: p, shown: p) }
            if let b = Self.lingeeAppBins.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                return Resolved(exe: b, shown: b, fallback: true)
            }
            return nil
        case .codex:
            if let p = ToolFinder.find(cli) { return Resolved(exe: p, shown: p) }
            let bundled = Self.appsRoot + "/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
            guard FileManager.default.isExecutableFile(atPath: bundled) else { return nil }
            return Resolved(exe: bundled, shown: bundled, fallback: true)
        case .zcode:
            let entry = Self.zcodeApp + "/Contents/Resources/glm/zcode.cjs"
            guard FileManager.default.fileExists(atPath: entry), let node = Self.zcodeNode() else { return nil }
            return Resolved(exe: node, pre: [entry], shown: Self.zcodeApp)
        default:
            guard let p = ToolFinder.find(cli) else { return nil }
            return Resolved(exe: p, shown: p)
        }
    }

    /// 能用：装好了、而且开关开着（各处挑 AI 都看这个）
    var installed: Bool { resolve() != nil }

    static func zcodeNode() -> String? {
        ToolFinder.find("node") ?? [NSHomeDirectory() + "/.zcode/cli/node-fallback/v1/node"].filter { _ in appsRoot == "/Applications" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// 这次的权限只读吗（只用到读文件、搜索、查网页）
    static func isReadOnly(_ tools: [String]) -> Bool { Set(tools).isSubset(of: readTools) }

    /// Kiro 工具名 → Claude Code 工具名
    static func claudeTools(_ tools: [String]) -> [String] {
        var out: [String] = []
        for t in tools {
            switch t {
            case "fs_read": out += ["Read"]
            case "grep": out += ["Grep"]
            case "glob": out += ["Glob", "LS"]
            case "web_search": out += ["WebSearch"]
            case "web_fetch": out += ["WebFetch"]
            case "fs_write": out += ["Edit", "Write"]
            case "execute_bash": out += ["Bash"]
            default: break
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// 一次性问答的参数（不含 exe；ZCode 的脚本路径由调用方放在最前）
    /// tools：允许用的工具（Kiro 的工具名）。只读时各家都用自己的只读模式；要写时才放开。
    func oneShotArgs(prompt: String, tools: [String], fallback: Bool = false, model: String? = nil) -> [String] {
        let selection = model.map { ["--model", $0] } ?? []
        let ro = Self.isReadOnly(tools)
        switch self {
        case .kiro:
            // --v2：默认引擎 v3 不看 --trust-tools，v2 才会真的按名单拦
            return ["chat"] + selection + ["--no-interactive", "--v2", "--trust-tools=" + tools.joined(separator: ","), "--output-format", "stream-json", prompt]
        case .lingee:
            if fallback {
                // 灵基客户端自带的程序是 opencode 一系：plan 是只读智能体
                return ["run"] + selection + ["--agent", ro ? "plan" : "build"] + (ro ? [] : ["--dangerously-skip-permissions"]) + ["--", prompt]
            }
            // 不问人：要授权的一律拒绝（默认）；要写时才出沙盒、放开授权
            return ["run"] + selection + ["--unattended", "--output", "text"] + (ro ? [] : ["--permission-level", "danger-full-access", "--approval-policy", "allow"]) + ["--", prompt]
        case .claude:
            // -p 模式下不在名单里的工具一律不让用（不会停下来问）
            return ["-p"] + selection + ["--output-format", "text", "--allowedTools", Self.claudeTools(tools).joined(separator: ","), "--", prompt]
        case .codex:
            return ["exec"] + selection + ["--skip-git-repo-check", "--color", "never", "--sandbox", ro ? "read-only" : "danger-full-access", "--", prompt]
        case .zcode:
            return ["-p", prompt, "--mode", ro ? "plan" : "yolo"]
        }
    }

    /// 输出里这些话说明还没登录
    static let loginSigns = ["Opening authentication page", "Please run /login", "Not logged in", "not logged in", "Please log in", "please log in",
                             "login required", "Login required", "Invalid API key", "未登录", "请先登录", "需要登录", "run `codex login`", "Authentication required"]
}

/// 一次性问答的结果
struct AIOut: Sendable {
    var runtime: AIRuntime
    var text: String = ""
    var sessionId: String? = nil
    var status: String = ""
    var error: String? = nil
    var timedOut = false
    var code: Int32 = 0
    var errTail: String = ""

    /// 没拿到能用的回答时的原因（超时由调用方自己说）
    var problem: String? {
        if let e = error { return e }
        if text.isEmpty { return "\(runtime.label) 没有给出回答" + (code != 0 || !errTail.isEmpty ? "（退出码 \(code)" + (errTail.isEmpty ? "）" : "：" + errTail + "）") : "") }
        return nil
    }
}

enum AIPrefs {
    static let key = "defaultAI"
    /// 主人在设置里选的；nil = 自动（本机第一个装了的）
    static var chosen: AIRuntime? {
        get {
            let raw = UserDefaults.standard.string(forKey: key) ?? ""
            // 以前选过、现在已经不支持的（Gemini、OpenCode 这类）：清掉，回到自动
            guard let r = AIRuntime(rawValue: raw) else { if !raw.isEmpty { UserDefaults.standard.removeObject(forKey: key) }; return nil }
            return r
        }
        set { UserDefaults.standard.set(newValue?.rawValue ?? "", forKey: key) }
    }
    /// 现在用哪个：测试可用 NOTCH_AI 指定；选了的装着就用它，否则用本机第一个装了的
    static func current() -> AIRuntime? {
        if let f = ProcessInfo.processInfo.environment["NOTCH_AI"], let r = AIRuntime(rawValue: f) { return r.installed ? r : nil }
        if let c = chosen, c.installed { return c }
        let inst = AIRuntime.allCases.filter { $0.installed }
        return inst.first { !HealthCache.unusable($0) } ?? inst.first
    }
    static var noneMsg: String {
        ToolSwitch.allOffButInstalled
            ? "外部工具里的 AI 都关掉了：到「设置 → 外部工具」打开一个"
            : "本机还没装能用的 AI 命令行：到「设置 → 外部工具」装一个（Kiro、灵基、Claude Code、Codex、ZCode 都可以）"
    }
}

// MARK: - 一次性问答

enum AIRunner {
    /// 用默认 AI 跑一次（没装任何 AI 时直接返回提示）
    static func ask(_ prompt: String, tools: [String] = ["fs_read", "grep", "glob"], cwd: String, timeout: TimeInterval,
                    runtime: AIRuntime? = nil, feature: FeatureAI = .background, image: URL? = nil, register: @escaping @Sendable (Process) -> Void = { _ in }) async -> AIOut? {
        guard let rt = runtime ?? feature.current() else { return nil }
        return await run(rt, prompt, tools: tools, cwd: cwd, timeout: timeout, model: feature.model(rt), image: image, register: register)
    }

    static func run(_ rt: AIRuntime, _ prompt: String, tools: [String], cwd: String, timeout: TimeInterval, model: String? = nil, image: URL? = nil,
                    register: @escaping @Sendable (Process) -> Void = { _ in }) async -> AIOut {
        guard let r = rt.resolve() else { return AIOut(runtime: rt, error: rt.missingMsg) }
        var pre = r.pre
        if rt == .zcode {
            guard let entry = ZCodeRuntime.prepare() else { return AIOut(runtime: rt, error: "ZCode.app 里没有命令行") }
            pre = [entry]
        }
        var args = rt.oneShotArgs(prompt: prompt, tools: tools, fallback: r.fallback, model: model)
        // 原生图片参数必须放在提示词分隔符之前。其他运行时按提示读取工作目录里的图片。
        if let image, (rt == .lingee && !r.fallback) || rt == .codex, let end = args.firstIndex(of: "--") {
            args.insert(contentsOf: ["--image", image.path], at: end)
        }
        // ZCode 在固定目录启动（找得到配置），用 --cwd 指到真正的工作目录
        if rt == .zcode { args += ["--cwd", cwd] }
        let dir = rt == .zcode ? ZCodeRuntime.workDir : cwd
        let env = rt.launchEnvironment(r.exe, fallback: r.fallback)
        let o = await ActionProc.run(r.exe, pre + args, cwd: dir, env: env, timeout: timeout, register: register)
        return interpret(rt, o)
    }

    /// 把输出整理成结果（拆出来方便测试）
    static func interpret(_ rt: AIRuntime, _ o: ActionProc.Out) -> AIOut {
        var out = AIOut(runtime: rt, timedOut: o.timedOut, code: o.code)
        let errText = AI.clean(String(decoding: o.err, as: UTF8.self))
        out.errTail = errSummary(errText)
        if rt == .kiro {
            let p = ActionProc.parse(o.out)
            out.text = p.text; out.sessionId = p.sessionId; out.status = p.status
            if let e = p.error { out.error = "kiro 报错：" + e }
            return out
        }
        let text = AI.clean(String(decoding: o.out, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
        let both = text + "\n" + errText
        if text.count < 600, AIRuntime.loginSigns.contains(where: { both.contains($0) }) {
            out.error = "\(rt.label) 还没登录：先在终端运行 \(rt.loginHint)"
            return out
        }
        if o.code != 0 && !o.timedOut {
            let why = out.errTail.isEmpty ? String(text.suffix(200)) : out.errTail
            out.error = "\(rt.label) 没跑成功（退出码 \(o.code)）" + (why.isEmpty ? "" : "：" + why)
            out.text = text
            return out
        }
        out.text = text
        out.status = "success"
        return out
    }

    /// 错误输出里挑最有用的几行：去掉调用栈，有 Error 字样的优先
    static func errSummary(_ s: String) -> String {
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("at ") && !$0.hasPrefix("> ") }
        if let e = lines.last(where: { $0.range(of: "error", options: .caseInsensitive) != nil }) { return String(e.prefix(200)) }
        return String(lines.suffix(2).joined(separator: " ").prefix(200))
    }
}

// MARK: - ZCode：命令行要从「往上 5 层有 config 文件夹」的位置启动才找得到配置

enum ZCodeRuntime {
    static var root: String { (AI.root as NSString).appendingPathComponent("zcode-runtime") }
    static var workDir: String {
        let d = (AI.root as NSString).appendingPathComponent("zcode")
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }
    /// 复制一份到固定目录，旁边链上 App 里的配置；ZCode 升级后自动重新复制
    static func prepare() -> String? {
        let res = AIRuntime.zcodeApp + "/Contents/Resources"
        let src = res + "/glm/zcode.cjs"
        let fm = FileManager.default
        guard fm.fileExists(atPath: src) else { return nil }
        let dstDir = root + "/a/b/c/d/x", dst = dstDir + "/zcode.cjs", cfg = root + "/config"
        try? fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: cfg)) != res + "/config" {
            try? fm.removeItem(atPath: cfg)
            try? fm.createSymbolicLink(atPath: cfg, withDestinationPath: res + "/config")
        }
        let a = try? fm.attributesOfItem(atPath: src), b = try? fm.attributesOfItem(atPath: dst)
        let same = (a?[.size] as? Int) == (b?[.size] as? Int)
            && (b?[.modificationDate] as? Date).map { $0 >= ((a?[.modificationDate] as? Date) ?? .distantFuture) } == true
        if !same {
            try? fm.removeItem(atPath: dst)
            guard (try? fm.copyItem(atPath: src, toPath: dst)) != nil else { return nil }
        }
        return dst
    }
    static var version: String? {
        (NSDictionary(contentsOfFile: AIRuntime.zcodeApp + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String)
    }
}
