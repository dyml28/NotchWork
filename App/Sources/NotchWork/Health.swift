import Foundation

// MARK: - AI 能不能用（装了不等于能用：没登录、模型不可用、账号停用）
// 检测在后台做，一次一个，结果存在本机设置里（12 小时内有效，换了安装位置就作废）。
// 弹窗只读缓存，不在打开时检测，所以不会拖慢。
// 检测方式尽量轻：有「登录状态」命令的就用它（Kiro、灵基、Claude、Codex），
// 没有轻量办法的（ZCode、灵基客户端自带的）只读地问一句「只回复 OK」。

struct AIHealth: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case ok, unusable, unknown }
    var state: State
    var reason: String = ""
    var at: Date = Date()
    /// 检测时找到的位置；换了位置（重装到别处）就重新检测
    var path: String = ""
    static let ttl: TimeInterval = 12 * 3600
}

enum HealthCache {
    private static let lock = NSLock()
    private static let key = "aiHealth"
    private static var map: [String: AIHealth] = {
        guard let d = UserDefaults.standard.data(forKey: key), var m = try? JSONDecoder().decode([String: AIHealth].self, from: d) else { return [:] }
        // 生产令牌可在应用外更新。旧的登录失败会让 ToolSwitch 自动跳过灵基，
        // 在本次启动第一次查找工具前失效，仍然尊重用户显式关闭的开关。
        let lingeeKey = AIRuntime.lingee.rawValue
        if let old = m[lingeeKey], old.state == .unusable,
           old.reason.contains("No login available") || old.reason.contains("没登录") || old.reason.contains("登录已过期") {
            m.removeValue(forKey: lingeeKey)
        }
        return m
    }()
    /// 测试用：不读不写本机设置
    static var memoryOnly = false

    /// 有效的检测结果（过期或位置变了返回 nil）
    static func get(_ rt: AIRuntime, now: Date = Date()) -> AIHealth? {
        lock.lock(); let h = map[rt.rawValue]; lock.unlock()
        guard let h, now.timeIntervalSince(h.at) < AIHealth.ttl, h.path == (rt.resolveRaw()?.shown ?? "") else { return nil }
        return h
    }
    static func set(_ rt: AIRuntime, _ h: AIHealth) {
        lock.lock(); map[rt.rawValue] = h; let m = map; lock.unlock()
        if !memoryOnly, let d = try? JSONEncoder().encode(m) { UserDefaults.standard.set(d, forKey: key) }
    }
    static func clear() { lock.lock(); map = [:]; lock.unlock() }

    /// 确定不能用（没检测过、检测超时都当作能用，免得误杀）
    static func unusable(_ rt: AIRuntime) -> Bool { get(rt)?.state == .unusable }
}

enum HealthCheck {
    /// 检测一个运行环境（会跑命令，几百毫秒到几十秒）
    static func check(_ rt: AIRuntime) async -> AIHealth {
        guard let r = rt.resolve() else { return AIHealth(state: .unusable, reason: "没装") }
        var h: AIHealth
        switch (rt, r.fallback) {
        case (.kiro, _):
            h = await status(r.exe, ["whoami"], rt)
        case (.lingee, false):
            h = await status(r.exe, ["model", "list"], rt)
        case (.claude, _):
            let o = await ActionProc.run(r.exe, ["auth", "status"], cwd: NSTemporaryDirectory(), env: ActionProc.env(forExe: r.exe), timeout: 30)
            let j = try? JSONSerialization.jsonObject(with: o.out) as? [String: Any]
            if let li = j?["loggedIn"] as? Bool { h = li ? AIHealth(state: .ok) : notLoggedIn(rt) }
            else { h = judge(rt, o) }
        case (.codex, _):
            h = await status(r.exe, ["login", "status"], rt)
        default:
            h = await ask(rt)
        }
        h.path = r.shown
        h.at = Date()
        return h
    }

    static func notLoggedIn(_ rt: AIRuntime) -> AIHealth { AIHealth(state: .unusable, reason: "没登录：在终端运行 \(rt.loginHint)") }

    /// 跑一个查登录状态的命令
    static func status(_ exe: String, _ args: [String], _ rt: AIRuntime) async -> AIHealth {
        let o = await ActionProc.run(exe, args, cwd: NSTemporaryDirectory(), env: rt.launchEnvironment(exe), timeout: 30)
        return judge(rt, o)
    }

    /// 按状态命令的输出判断（拆出来方便测试）
    static func judge(_ rt: AIRuntime, _ o: ActionProc.Out) -> AIHealth {
        if o.timedOut { return AIHealth(state: .unknown, reason: "检测超时") }
        let text = AI.clean(String(decoding: o.out, as: UTF8.self) + "\n" + String(decoding: o.err, as: UTF8.self))
        let low = text.lowercased()
        let signs = AIRuntime.loginSigns.map { $0.lowercased() } + ["not authenticated", "not signed in", "unauthorized", "token expired", "登录已过期"]
        if signs.contains(where: { low.contains($0) }) { return notLoggedIn(rt) }
        if o.code != 0 {
            let why = AIRunner.errSummary(text)
            return AIHealth(state: .unusable, reason: "检测没通过（退出码 \(o.code)）" + (why.isEmpty ? "" : "：" + why))
        }
        return AIHealth(state: .ok)
    }

    /// 没有轻量办法的：只读地问一句
    static func ask(_ rt: AIRuntime) async -> AIHealth {
        let o = await AIRunner.run(rt, "只回复 OK 两个字母，不要做别的", tools: ["fs_read"], cwd: AI.dir(rt.rawValue), timeout: 90)
        return fromAnswer(o)
    }

    static func fromAnswer(_ o: AIOut) -> AIHealth {
        if o.timedOut { return AIHealth(state: .unknown, reason: "检测超时") }
        if let p = o.problem {
            let low = p.lowercased()
            if low.contains("no longer supported") || low.contains("ineligible") || low.contains("not eligible") {
                return AIHealth(state: .unusable, reason: "账号不能用了（服务方说这个账号或登录方式已不再支持），换个登录方式或账号。原话：" + String(p.prefix(160)))
            }
            return AIHealth(state: .unusable, reason: String(p.prefix(240)))
        }
        return AIHealth(state: .ok)
    }
}
