import Foundation

// MARK: - 灵基：在桌宠里回复灵基对话
// 灵基本机跑着一个只监听 127.0.0.1 的小服务。找到它、拿暗号、核对身份，之后只调用下面白名单里的几个接口。
// 全部在后台线程里同步调用（带超时），不会卡界面；任何一步失败都当作「灵基没开」，安静降级。

enum LingeeChannel: String, Sendable {
    case stable, beta

    var label: String { self == .stable ? "灵基" : "灵基 Beta" }
    var home: String { NSHomeDirectory() + (self == .stable ? "/.lingeebuild" : "/.lingeebuild-beta") }

    /// 登记里的工具名 → 通道；DevOps 渠道端口和目录没验证过，先不支持
    init?(tool: String) {
        if tool == "灵基" { self = .stable }
        else if tool == "灵基 Beta" { self = .beta }
        else { return nil }
    }
}

struct LingeeInstance: Sendable {
    var channel: LingeeChannel
    var port: Int
    var secret: String
    var profileDir: String
    var dbPath: String { profileDir + "/data/lingeebuild.db" }
}

struct LingeePerm: Equatable, Identifiable, Sendable {
    var id: String            // 待确认请求的编号
    var sessionId: String
    var kind: String          // bash 之类
    var command: String       // 要执行的命令（或文件路径）
    var reason: String        // 为什么要确认，如「要写工作目录之外的文件」
}

/// 对用户只开放这两种回答。故意没有「永远允许」，写不出来
enum LingeePermReply: String, Sendable { case once, reject }

enum LingeeFind {
    /// 当前账号的 profile 目录：读 current-profile.json 的 buildDir（目录必须真的存在）
    static func profileDir(_ ch: LingeeChannel) -> String? {
        guard let d = FileManager.default.contents(atPath: ch.home + "/current-profile.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let dir = j["buildDir"] as? String, !dir.isEmpty,
              FileManager.default.fileExists(atPath: dir) else { return nil }
        return dir
    }

    /// 当前账号的会话库（只读用）；不回退到旧库
    static func dbPath(_ ch: LingeeChannel) -> String? {
        guard let p = profileDir(ch) else { return nil }
        let db = p + "/data/lingeebuild.db"
        return FileManager.default.fileExists(atPath: db) ? db : nil
    }

    /// 找到正在运行的灵基并核对身份；暗号每次灵基重启都会变，所以每次都重读。找不到就是 nil（当作没开）
    static func instance(_ ch: LingeeChannel) -> LingeeInstance? {
        guard let dir = profileDir(ch),
              let d = FileManager.default.contents(atPath: dir + "/server.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let port = (j["port"] as? NSNumber)?.intValue, port > 0,
              let secret = j["desktopSessionSecret"] as? String, !secret.isEmpty else { return nil }
        let want = ((j["runtime"] as? [String: Any])?["instanceId"] as? String) ?? ""
        let inst = LingeeInstance(channel: ch, port: port, secret: secret, profileDir: dir)
        // 免鉴权的健康检查：返回的实例号要和 server.json 里的一致，防止端口被别的程序占了
        guard let r = LingeeHTTP.send(inst, "GET", "/global/health", auth: false), r.code == 200,
              let hj = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
              (hj["healthy"] as? Bool) == true,
              let got = hj["instanceId"] as? String, !want.isEmpty, got == want else { return nil }
        return inst
    }
}

enum LingeeHTTP {
    struct Resp { var code: Int; var body: Data }

    /// 底层请求：只给本文件里的白名单函数用。不带 Origin，带暗号头
    fileprivate static func send(_ i: LingeeInstance, _ method: String, _ path: String, query: [(String, String)] = [],
                                 body: Data? = nil, auth: Bool = true, timeout: TimeInterval = 4) -> Resp? {
        var q = ""
        if !query.isEmpty { q = "?" + query.map { $0.0 + "=" + enc($0.1) }.joined(separator: "&") }
        guard let url = URL(string: "http://127.0.0.1:\(i.port)\(path)\(q)") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpShouldHandleCookies = false
        if auth { req.setValue(i.secret, forHTTPHeaderField: "X-Lingee-Desktop-Session") }
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 2
        cfg.connectionProxyDictionary = [:]     // 本机直连，不走系统代理
        let s = URLSession(configuration: cfg)
        defer { s.finishTasksAndInvalidate() }
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var out: Resp?
        s.dataTask(with: req) { data, resp, err in
            if err == nil, let h = resp as? HTTPURLResponse { out = Resp(code: h.statusCode, body: data ?? Data()) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 3)
        return out
    }

    static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }
}

/// 桌宠对灵基的全部调用都在这里，只有这几个：列状态、读待确认、发消息、停止、回答确认。
/// 没有通用转发，不碰改文件之类的接口。会话编号只许字母数字下划线。
enum LingeeAPI {
    enum Failure: Error, Equatable { case offline, rejected(Int), badId }

    static func validId(_ s: String) -> Bool {
        !s.isEmpty && s.count < 80 && s.unicodeScalars.allSatisfy { ($0.value < 128) && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }

    /// GET /global/session/status：这个会话在不在跑（busy / retry）。连不上返回 nil
    static func isBusy(_ i: LingeeInstance, session: String) -> Bool? {
        guard let r = LingeeHTTP.send(i, "GET", "/global/session/status"), r.code == 200,
              let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] else { return nil }
        for (_, v) in j {
            if let m = v as? [String: Any], let s = m[session] as? [String: Any] {
                let t = (s["type"] as? String) ?? ""
                return t != "idle" && !t.isEmpty
            }
        }
        return false
    }

    /// GET /permission?directory=：这个目录下等主人确认的请求（必须带目录，不带只返回空）。连不上返回 nil
    static func permissions(_ i: LingeeInstance, directory: String) -> [LingeePerm]? {
        guard !directory.isEmpty,
              let r = LingeeHTTP.send(i, "GET", "/permission", query: [("directory", directory)]), r.code == 200,
              let arr = try? JSONSerialization.jsonObject(with: r.body) as? [[String: Any]] else { return nil }
        return arr.compactMap { p in
            guard let id = p["id"] as? String, let sid = p["sessionID"] as? String, validId(id) else { return nil }
            let meta = p["metadata"] as? [String: Any] ?? [:]
            let pats = (p["patterns"] as? [String]) ?? []
            let cmd = (meta["command"] as? String) ?? pats.joined(separator: "\n")
            var reason = ""
            if let esc = meta["sandboxEscalation"] as? [String: Any], let why = esc["reason"] as? String {
                switch why {
                case "external-write": reason = "要写工作目录之外的文件"
                default: reason = "要放开沙盒权限（" + why + "）"
                }
            }
            return LingeePerm(id: id, sessionId: sid, kind: (p["permission"] as? String) ?? "", command: cmd, reason: reason)
        }
    }

    /// POST /session/:id/prompt_async：发一条消息。AI 在跑就排队到这一轮结束后。带 submissionId 防重复
    static func send(_ i: LingeeInstance, session: String, directory: String, text: String) -> Result<Void, Failure> {
        guard validId(session) else { return .failure(.badId) }
        let body: [String: Any] = ["parts": [["type": "text", "text": text]], "submissionId": UUID().uuidString]
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let r = LingeeHTTP.send(i, "POST", "/session/\(session)/prompt_async", query: [("directory", directory)], body: data, timeout: 10)
        else { return .failure(.offline) }
        if r.code == 204 { return .success(()) }
        if r.code == 200, let j = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any], (j["accepted"] as? Bool) == true { return .success(()) }
        return .failure(.rejected(r.code))
    }

    /// POST /session/:id/abort：停止正在跑的会话
    static func abort(_ i: LingeeInstance, session: String, directory: String) -> Result<Void, Failure> {
        guard validId(session) else { return .failure(.badId) }
        guard let r = LingeeHTTP.send(i, "POST", "/session/\(session)/abort", query: [("directory", directory)], body: Data("{}".utf8)) else { return .failure(.offline) }
        return (200..<300).contains(r.code) ? .success(()) : .failure(.rejected(r.code))
    }

    /// POST /permission/:id/reply：只能「允许这一次」或「拒绝」
    static func reply(_ i: LingeeInstance, permission: String, directory: String, _ a: LingeePermReply) -> Result<Void, Failure> {
        guard validId(permission) else { return .failure(.badId) }
        let body = Data("{\"reply\":\"\(a.rawValue)\"}".utf8)
        guard let r = LingeeHTTP.send(i, "POST", "/permission/\(permission)/reply", query: [("directory", directory)], body: body) else { return .failure(.offline) }
        return (200..<300).contains(r.code) ? .success(()) : .failure(.rejected(r.code))
    }
}

// MARK: - 把登记里的对话对上灵基里的真实会话
// 登记用的是 worktrack new-id 拿的 12 位编号，不是灵基的会话号。
// 灵基里的 AI 每次登记都会把这个编号写进它跑的命令（--session "编号"），命令记录在灵基的会话库里。
// 所以：在当前账号的会话库里找「出现过这个编号的会话」。编号是随机生成的，撞上别的会话的可能几乎没有；
// 找到 0 个或 2 个以上（折算到主会话后）都不回复，宁可不发也不发错。

enum LingeeMatch {
    struct Found: Equatable { var session: String; var directory: String; var title: String }
    enum Result: Equatable { case found(Found), notFound(String) }

    static func isWorktrackId(_ s: String) -> Bool {
        s.count == 12 && s.unicodeScalars.allSatisfy { ("0"..."9").contains(Character($0)) || ("a"..."f").contains(Character($0)) }
    }

    static func resolve(session: String, dbPath: String) -> Result {
        guard let db = SQLiteRO(dbPath) else { return .notFound("读不了灵基的会话库，没法确定是哪个会话") }
        var ids: [String] = []
        if session.hasPrefix("ses_") {                       // 进行中页签：本来就是灵基的真实会话号
            ids = [session]
        } else if isWorktrackId(session) {
            ids = db.query("SELECT DISTINCT session_id FROM part WHERE instr(data, ?1) > 0 LIMIT 20", [.text(session)]).compactMap { $0[0].text }
        } else {
            return .notFound("这条对话的编号不是灵基登记用的格式，对不上灵基的会话")
        }
        var roots = Set<String>()
        for id in ids {
            var cur = id
            for _ in 0..<6 {                                  // 子会话折算到它的主会话
                guard let r = db.query("SELECT parent_id FROM session WHERE id = ?1", [.text(cur)]).first else { cur = ""; break }
                if let p = r[0].text, !p.isEmpty { cur = p } else { break }
            }
            if !cur.isEmpty { roots.insert(cur) }
        }
        if roots.isEmpty { return .notFound("在灵基的会话记录里没找到这条对话的编号，对不上会话，所以不能回复") }
        if roots.count > 1 { return .notFound("这条对话的编号出现在灵基的多个会话里，没法确定发到哪个，所以不回复") }
        let sid = roots.first!
        guard let row = db.query("SELECT directory, title, time_archived FROM session WHERE id = ?1", [.text(sid)]).first,
              let dir = row[0].text, !dir.isEmpty else { return .notFound("灵基里已经没有这个会话了") }
        if !row[2].isNull { return .notFound("灵基里这个会话已经归档，不能回复") }
        return .found(Found(session: sid, directory: dir, title: row[1].text ?? ""))
    }
}
