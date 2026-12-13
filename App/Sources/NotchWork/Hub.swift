import AppKit
import Foundation
import Security

// MARK: - 后台入口：桌宠开着时，本机的命令行（bin/notchctl）通过它读写桌宠里的数据
// 只在本机：Unix socket 文件放在 <数据目录>/hub/ 下，目录只有主人自己能进（0700），socket 文件 0600；
// 每次启动换一个暗号，存在同目录的 token 文件里（0600），请求里带上暗号才处理。
// 写操作一律调桌宠自己现成的那段代码（Store.addNote、ReplyStore.send、ActionStore.run……），不另起一份直接改数据文件。
// 协议：一个连接一个请求，一行 JSON 进、一行 JSON 出。
//   进：{"token":"…","group":"note","cmd":"add","args":{"text":"…"}}
//   出：{"ok":true,"result":…} 或 {"ok":false,"error":{"message":"…"}}

enum HubPaths {
    static var dir: String { (Paths.home as NSString).appendingPathComponent("hub") }
    static var socket: String { (dir as NSString).appendingPathComponent("hub.sock") }
    static var token: String { (dir as NSString).appendingPathComponent("token") }
    /// 命令行：和 worktrack 放在一起
    static var cli: String { (Paths.home as NSString).appendingPathComponent("bin/notchctl") }
    /// 给 AI 用的完整命令：数据目录不是默认位置（测试）时带上 --home
    static var cliCommand: String {
        ProcessInfo.processInfo.environment["NOTCH_HOME"] == nil ? cli : cli + " --home " + Paths.home
    }
}

struct HubError: Error { var message: String }

final class HubServer: @unchecked Sendable {
    static let shared = HubServer()
    private var fd: Int32 = -1
    private var token = ""
    private(set) var running = false
    /// 最近的调用（给「助手」页签显示调了哪些命令用不上，这里只留给排查）
    var log: (String) -> Void = { _ in }

    /// 起服务：失败就返回原因（桌宠照常用，只是命令行连不上）
    @discardableResult
    func start() -> String? {
        guard !running else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: HubPaths.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(HubPaths.dir, 0o700)
        // 暗号：32 字节随机数，十六进制
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return "生成暗号失败" }
        token = bytes.map { String(format: "%02x", $0) }.joined()
        let tf = open(HubPaths.token, O_CREAT | O_TRUNC | O_WRONLY, 0o600)
        guard tf >= 0 else { return "写不了暗号文件" }
        fchmod(tf, 0o600)
        let td = Array(token.utf8)
        _ = td.withUnsafeBytes { write(tf, $0.baseAddress, td.count) }
        close(tf)

        let path = HubPaths.socket
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return "建不了 socket" }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pb = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard pb.count < cap else { close(s); return "socket 路径太长" }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pb)
            raw[pb.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(s); return "绑定 socket 失败（\(errno)）" }
        chmod(path, 0o600)
        guard listen(s, 16) == 0 else { close(s); return "监听失败" }
        fd = s
        running = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "notch-hub"
        t.start()
        return nil
    }

    private func acceptLoop() {
        while running {
            let c = accept(fd, nil, nil)
            if c < 0 { if errno == EINTR { continue }; usleep(100_000); continue }
            // 只接同一个用户的连接
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(c, &uid, &gid) != 0 || uid != getuid() { close(c); continue }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while data.count < 4 << 20 {
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if buf[..<n].contains(10) { break }
        }
        if let nl = data.firstIndex(of: 10) { data = data[..<nl] }
        let reply: [String: Any]
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if !Self.same((j["token"] as? String) ?? "", token) {
                reply = Self.fail("暗号不对：桌宠可能刚重启过，重新运行命令即可")
            } else {
                let g = (j["group"] as? String) ?? "", cmd = (j["cmd"] as? String) ?? ""
                let args = (j["args"] as? [String: Any]) ?? [:]
                let sem = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var out: [String: Any] = [:]
                let argsBox = HubArgs(args)
                Task { @MainActor in
                    out = await Hub.handle(g, cmd, argsBox.v)
                    sem.signal()
                }
                // 最长等 20 分钟（立即刷新云之家、等动作跑完会比较久）
                if sem.wait(timeout: .now() + 1200) == .timedOut { reply = Self.fail("桌宠处理超时") } else { reply = out }
            }
        } else {
            reply = Self.fail("看不懂请求，要一行 JSON")
        }
        var d = (try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])) ?? Data("{\"ok\":false}".utf8)
        d.append(10)
        d.withUnsafeBytes { p in
            var off = 0
            while off < d.count {
                let n = write(c, p.baseAddress! + off, d.count - off)
                if n <= 0 { break }
                off += n
            }
        }
    }

    static func fail(_ m: String) -> [String: Any] { ["ok": false, "error": ["message": m]] }

    /// 比较暗号，不因前几位对上就提前返回
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count, !y.isEmpty else { return false }
        var r: UInt8 = 0
        for i in 0..<x.count { r |= x[i] ^ y[i] }
        return r == 0
    }
}

final class HubArgs: @unchecked Sendable { let v: [String: Any]; init(_ v: [String: Any]) { self.v = v } }

// MARK: - 各功能的命令

@MainActor
enum Hub {
    /// 测试用：设了 NOTCH_HUB_DRYRUN=文件 时，会发到别的 AI 对话的写操作只记进这个文件，不真发
    static var dryRunFile: String? { ProcessInfo.processInfo.environment["NOTCH_HUB_DRYRUN"] }

    static func handle(_ group: String, _ cmd: String, _ a: [String: Any]) async -> [String: Any] {
        do {
            let r: Any
            switch group {
            case "todo": r = try await todo(cmd, a)
            case "note": r = try note(cmd, a)
            case "conv": r = try await conv(cmd, a)
            case "run": r = try await running(cmd, a)
            case "action": r = try await action(cmd, a)
            case "yzj": r = try await yzj(cmd, a)
            case "ping": r = ["pong": true, "home": Paths.home]
            default: throw HubError(message: "没有「\(group)」这组命令，可用：todo note conv run action yzj")
            }
            return ["ok": true, "result": r]
        } catch let e as HubError {
            return HubServer.fail(e.message)
        } catch {
            return HubServer.fail(error.localizedDescription)
        }
    }

    // MARK: 参数小工具
    static func str(_ a: [String: Any], _ k: String) -> String? {
        if let s = a[k] as? String { let t = s.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
        if let n = a[k] as? NSNumber { return n.stringValue }
        return nil
    }
    static func need(_ a: [String: Any], _ k: String, _ what: String) throws -> String {
        guard let v = str(a, k) else { throw HubError(message: "缺少 --\(k)（\(what)）") }
        return v
    }
    static func flag(_ a: [String: Any], _ k: String) -> Bool { (a[k] as? Bool) ?? ((a[k] as? NSNumber)?.boolValue ?? false) }
    static func int(_ a: [String: Any], _ k: String, _ d: Int) -> Int { (a[k] as? NSNumber)?.intValue ?? Int(str(a, k) ?? "") ?? d }
    static func unknown(_ group: String, _ cmd: String, _ list: String) -> HubError {
        HubError(message: "「\(group)」下没有「\(cmd)」命令，可用：\(list)")
    }

    /// 在主线程上等某个条件成立，最多等 timeout 秒
    @discardableResult
    static func wait(_ timeout: TimeInterval, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return true
    }

    static func dryRun(_ what: String, _ detail: [String: Any]) -> [String: Any]? {
        guard let f = dryRunFile else { return nil }
        var d = detail; d["what"] = what
        if let j = try? JSONSerialization.data(withJSONObject: d), var s = String(data: j, encoding: .utf8) {
            s += "\n"
            if let h = FileHandle(forWritingAtPath: f) { h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close() }
            else { FileManager.default.createFile(atPath: f, contents: Data(s.utf8)) }
        }
        return ["dryRun": true, "message": "测试模式：没有真发，只记下了要做的事"]
    }

    static let isoOut: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.timeZone = .current; return f }()
    static func ts(_ d: Date?) -> String { d.map { isoOut.string(from: $0) } ?? "" }

    // MARK: AI 待办
    static func todo(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let s = AITodoStore.shared
        switch cmd {
        case "list":
            if !s.loaded || flag(a, "refresh") {
                await wait(25) { !s.refreshing }
                s.refresh()
                await wait(25) { !s.refreshing }
            }
            return [
                // count / needsYou：「需要你」的事项条数，和 Orca、小龙红珠一致；replied：其中你已回复、对方还没处理的条数；
                // unanswered：旧口径，本地还没回复的问题数（只作参考）
                "count": s.sortedItems.count, "needsYou": s.badge, "replied": s.repliedCount, "unanswered": s.unansweredQuestions,
                "errors": s.errors, "warnings": s.warnings,
                "items": s.sortedItems.map { todoJSON($0) },
            ] as [String: Any]
        case "answer":
            let id = try need(a, "id", "事项编号，todo list 里的 id")
            if !s.loaded { s.refresh(); await wait(25) { !s.refreshing } }
            guard let it = s.item(id) else { throw HubError(message: "没找到事项 \(id)，可能已经处理完了；先跑 todo list 看看") }
            if dryRunFile != nil && it.uid != "demo" { throw HubError(message: "测试模式下不回答真实事项") }
            var answers: [String] = (a["answer"] as? [String]) ?? (str(a, "answer").map { [$0] } ?? [])
            answers = answers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !answers.isEmpty else { throw HubError(message: "缺少 --answer（答案；有几个问题就按顺序给几个）") }
            if s.repliedAll(it) && !s.isAgain(it) {
                // 回过了但对方还没处理：要明确加 --again 才再回复一次（覆盖本地记录），免得重复发
                guard flag(a, "again") else { throw HubError(message: "这个事项你已经回复过，对方还没处理；要再回复一次加 --again") }
                s.startAgain(it)
            }
            let pend = s.pendingIdx(it)
            guard !pend.isEmpty else { throw HubError(message: "这个事项的问题都已经回答过了") }
            var pairs: [(Int, String)] = []
            if let idx = a["index"] as? NSNumber ?? Int(str(a, "index") ?? "").map({ NSNumber(value: $0) }) {
                let i = idx.intValue - 1
                guard pend.contains(i) else { throw HubError(message: "第 \(idx) 个问题不存在或已经回答过") }
                pairs = [(i, answers[0])]
            } else {
                // 给的答案数和没发出的问题数一样：按顺序全答；否则先填还没选过答案的问题
                let open = pend.filter { !s.isAnswered(it, $0) }
                let targets = answers.count == pend.count ? pend : open
                guard answers.count <= targets.count else { throw HubError(message: "给了 \(answers.count) 个答案，但只有 \(targets.count) 个问题没答") }
                pairs = Array(zip(targets, answers))
            }
            for (i, t) in pairs { applyAnswer(s, it, i, t) }
            await wait(40) { !s.isSending(it) }
            let after = s.item(id) ?? it
            let left = s.pendingIdx(after)
            if let e = s.sendErrors[AITodoStore.sendKey(it)] { throw HubError(message: e) }
            if left.isEmpty || pairs.allSatisfy({ s.isReplied(it, $0.0) }) {
                return ["sent": true, "message": "已回复到事项所在的对话", "item": todoJSON(after)] as [String: Any]
            }
            let notYet = left.filter { !s.isAnswered(after, $0) }.map { $0 + 1 }
            return ["sent": false, "message": "已记下答案；还有第 \(notYet.map(String.init).joined(separator: "、")) 个问题没答，全部答完才会一起发出", "item": todoJSON(after)] as [String: Any]
        case "refresh":
            await wait(25) { !s.refreshing }
            s.refresh(); await wait(25) { !s.refreshing }
            return ["count": s.sortedItems.count, "needsYou": s.badge, "replied": s.repliedCount, "unanswered": s.unansweredQuestions]
        default: throw unknown("todo", cmd, "list answer refresh")
        }
    }

    /// 和界面上点选项一样：对上选项就点那个选项，对不上就当「其他（自己写）」
    static func applyAnswer(_ s: AITodoStore, _ it: TodoItem, _ i: Int, _ t: String) {
        let d = it.decisions[i]
        let labels = d.replies.map(\.label)
        if d.multi {
            let parts = t.split(whereSeparator: { "、,，;；".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var others: [String] = []
            for p in parts {
                if let l = labels.first(where: { $0 == p }) {
                    if !s.selection(it, i).contains(l) { s.choose(it, i, label: l) }
                } else { others.append(p) }
            }
            if others.isEmpty { s.confirmMulti(it, i) } else { s.chooseOther(it, i, text: others.joined(separator: "、")) }
        } else if let l = labels.first(where: { $0 == t }) {
            s.choose(it, i, label: l)
        } else {
            s.chooseOther(it, i, text: t)
        }
    }

    static func todoJSON(_ it: TodoItem) -> [String: Any] {
        let s = AITodoStore.shared
        return [
            "id": it.id, "title": it.title, "from": it.sourceLabel, "number": it.number,
            "replied": s.repliedAll(it),
            "chat": it.chatTitle, "gist": it.gist, "askedAt": ts(it.askedAt),
            "questions": it.decisions.enumerated().map { (i, d) in
                [
                    "index": i + 1, "question": d.question, "multi": d.multi,
                    "options": d.replies.map { r in ["label": r.label, "detail": r.detail ?? "", "recommended": r.recommended] as [String: Any] },
                    "answered": s.replied[AITodoStore.key(it, i)] ?? "",
                    "picked": s.selection(it, i),
                ] as [String: Any]
            },
        ]
    }

    // MARK: 备忘
    static func note(_ cmd: String, _ a: [String: Any]) throws -> Any {
        let st = Store.shared
        switch cmd {
        case "list", "search":
            var l = st.notes
            let q = str(a, "q") ?? str(a, "query") ?? ""
            let words = q.lowercased().split(whereSeparator: { $0 == " " || $0 == "　" }).map(String.init)
            if !words.isEmpty { l = l.filter { n in words.allSatisfy { n.text.lowercased().contains($0) } } }
            let limit = int(a, "limit", 50)
            return ["total": st.notes.count, "matched": l.count, "notes": l.prefix(limit).map(noteJSON)] as [String: Any]
        case "add":
            let t = try need(a, "text", "备忘内容")
            let before = Set(st.notes.map(\.id))
            st.addNote(t)
            guard let n = st.notes.first(where: { !before.contains($0.id) }) else { throw HubError(message: "没存上") }
            return ["note": noteJSON(n)]
        case "edit":
            let id = try need(a, "id", "备忘编号"), t = try need(a, "text", "新内容")
            guard st.notes.contains(where: { $0.id == id }) else { throw HubError(message: "没找到备忘 \(id)") }
            st.editNote(id, t)
            return ["note": noteJSON(st.notes.first { $0.id == id }!)]
        case "delete":
            let id = try need(a, "id", "备忘编号")
            guard let n = st.notes.first(where: { $0.id == id }) else { throw HubError(message: "没找到备忘 \(id)") }
            st.deleteNote(id)
            return ["deleted": id, "text": n.text]
        default: throw unknown("note", cmd, "list search add edit delete")
        }
    }

    static func noteJSON(_ n: Note) -> [String: Any] {
        ["id": n.id, "text": n.text, "createdAt": n.createdAt ?? "", "ago": Store.shared.noteAgo(n), "images": (n.images ?? []).count]
    }

    // MARK: 对话（含主题卡片、待测）
    static func conv(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let st = Store.shared
        switch cmd {
        case "list":
            var l = flag(a, "all") ? Array(st.data.conversations.suffix(int(a, "limit", 100)).reversed()) : st.sorted(st.open)
            if let w = str(a, "work") { l = l.filter { normWorkName($0.work) == normWorkName(w) } }
            if flag(a, "waiting") { l = l.filter { $0.waitingMe } }
            let groups = st.openGroups().map { g in ["work": g.work, "count": g.list.count, "waitingMe": g.list.filter { $0.waitingMe }.count] as [String: Any] }
            return ["open": st.open.count, "waitingMe": st.open.filter { $0.waitingMe }.count, "groups": groups, "conversations": l.map(convJSON)] as [String: Any]
        case "topics":
            let k = TopicKind(rawValue: str(a, "kind") ?? "conv") ?? .conv
            let ts = TopicStore.shared
            let byKey = Dictionary(ts.items(k).map { ($0.key, $0) }, uniquingKeysWith: { x, _ in x })
            return ["kind": k.rawValue, "cards": ts.cards(k).map { c in
                ["id": c.id, "title": c.title, "summary": c.summary,
                 "items": c.items.compactMap { byKey[$0] }.map { ["key": $0.key, "title": $0.title, "convId": $0.conv?.id ?? $0.pending?.convId ?? ""] }] as [String: Any]
            }, "error": ts.error(k) ?? ""] as [String: Any]
        case "tests":
            PendingStore.shared.reload()
            let l = PendingStore.shared.items
            return ["count": l.count, "overdue": PendingStore.shared.overdue, "tests": l.map { p in
                ["id": p.id, "text": p.text, "age": Age.label(p.minutes, dayOnly: p.dayOnly), "from": p.convId == nil ? "清单" : "对话", "convId": p.convId ?? ""] as [String: Any]
            }] as [String: Any]
        case "tested":
            let id = try need(a, "id", "待测项编号（conv tests 里的 id）或对话编号")
            PendingStore.shared.reload()
            let its = TopicStore.shared.items(.test)
            if let it = its.first(where: { $0.pending?.id == id || $0.key == id }) {
                let r = TopicStore.markTested([it])
                guard r.first?.ok == true else { throw HubError(message: "没勾上：清单刚被改过或找不到这一行") }
                return ["done": true, "text": it.title]
            }
            if let c = st.data.conversations.first(where: { $0.id == id }) {
                if let it = its.first(where: { $0.pending?.convId == c.id }) { _ = TopicStore.markTested([it]) } else { st.setStage(c.id, .tested) }
                PendingStore.shared.reload()
                return ["done": true, "text": c.title]
            }
            throw HubError(message: "没找到待测项 \(id)；先跑 conv tests 看 id")
        case "end":
            let id = try need(a, "id", "对话编号")
            guard let c = st.data.conversations.first(where: { $0.id == id }) else { throw HubError(message: "没找到对话 \(id)") }
            st.end(id)
            return ["ended": id, "title": c.title]
        case "reply":
            let id = try need(a, "id", "对话编号"), text = try need(a, "text", "要回复的话")
            guard let c = st.data.conversations.first(where: { $0.id == id }) else { throw HubError(message: "没找到对话 \(id)") }
            let rs = ReplyStore.shared
            await rs.refresh(c)
            guard let info = rs.info[c.id] else { throw HubError(message: "判断不了这条对话能不能回复") }
            if case .none(let why) = info.route { throw HubError(message: why.isEmpty ? "这条对话不支持在桌宠里回复" : why) }
            var lingee = false
            if case .lingee = info.route { lingee = true }
            if info.running && !lingee { throw HubError(message: "这条对话正在跑，等它停了再回") }
            if rs.isBusy(c.id) { throw HubError(message: "上一条回复还没发完") }
            if let d = dryRun("conv.reply", ["id": id, "text": text]) { return d }
            rs.send(c, route: info.route, text: text)
            await wait(25) { rs.state(c.id)?.phase != .sendingOrca }
            let s = rs.state(c.id)
            switch s?.phase {
            case .failed?: throw HubError(message: s?.error ?? "发送失败")
            case .running?:
                switch info.route {
                case .crew, .crewFresh: return ["sent": true, "message": "已发到 Kiro Crew，正在后台回答，回答会显示在这条对话的卡片里"]
                default: return ["sent": true, "message": "已发出，Kiro 正在后台回答，回答会显示在这条对话的卡片里"]
                }
            case .sentLingee?: return ["sent": true, "message": "已发到灵基里的这个会话" + ((s?.answer ?? "").isEmpty ? "" : "（\(s!.answer)）")]
            default: return ["sent": true, "message": "已发到 Orca 里的原聊天"]
            }
        default: throw unknown("conv", cmd, "list topics tests tested end reply")
        }
    }

    static func convJSON(_ c: Conv) -> [String: Any] {
        let st = Store.shared
        return [
            "id": c.id, "tool": c.tool, "work": c.work, "title": c.title, "next": c.next ?? "",
            "who": c.waitingMe ? "等我" : "AI 在做", "open": c.isOpen, "stage": c.stageValue?.label ?? "",
            "item": c.item ?? "", "testWhat": c.testWhat ?? "", "hang": Age.label(st.hangMinutes(c)), "lastMoved": st.agoText(c),
        ]
    }

    // MARK: 进行中
    static func running(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let rs = RunningStore.shared
        func refresh() async {
            rs.refresh()
            await wait(15) { rs.loaded }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        func find() async throws -> RunItem {
            let id = try need(a, "id", "会话编号，run list 里的 id")
            if rs.items.first(where: { $0.id == id || $0.sessionId == id }) == nil { await refresh() }
            guard let it = rs.items.first(where: { $0.id == id || $0.sessionId == id }) else { throw HubError(message: "这个会话已经不在跑了") }
            return it
        }
        /// 进行中的灵基会话借「对话」的壳走回复那套代码（和详情弹窗里一样）
        func shell(_ it: RunItem) throws -> Conv {
            guard it.kind == .lingee, LingeeChannel(tool: it.tool) != nil else {
                throw HubError(message: "\(it.tool) 的会话在桌宠里只能看，不能发消息、停止或回答授权（界面上也一样）")
            }
            return Conv(id: "run:" + it.id, tool: it.tool, session: it.sessionId, work: "", title: it.title, next: nil, who: "ai", size: "small", status: "open")
        }
        switch cmd {
        case "list":
            await refresh()
            return ["count": rs.items.count, "sessions": rs.items.map { it in
                ["id": it.id, "tool": it.tool, "title": it.title, "project": it.project, "running": runElapsed(it.since),
                 "waitingPermission": it.pending, "from": it.parentName, "work": rs.workName(it) ?? "",
                 "canControl": it.kind == .lingee && LingeeChannel(tool: it.tool) != nil] as [String: Any]
            }] as [String: Any]
        case "messages":
            let it = try await find()
            rs.loadMessages(it)
            await wait(10) { rs.messages[it.id] != nil }
            return ["messages": (rs.messages[it.id] ?? []).prefix(int(a, "limit", 10)).map { ["at": ts($0.at), "text": String($0.text.prefix(2000))] }]
        case "perms":
            let it = try await find(), c = try shell(it)
            await ReplyStore.shared.refresh(c)
            return ["perms": (ReplyStore.shared.info[c.id]?.perms ?? []).map { ["id": $0.id, "kind": $0.kind, "command": $0.command, "reason": $0.reason] }]
        case "send":
            let it = try await find(), c = try shell(it), text = try need(a, "text", "要发的话")
            let r = ReplyStore.shared
            await r.refresh(c)
            guard let info = r.info[c.id], info.route.canReply else { throw HubError(message: "灵基没开，发不了") }
            if let d = dryRun("run.send", ["id": it.id, "text": text]) { return d }
            r.send(c, route: info.route, text: text)
            await wait(20) { r.state(c.id)?.phase != .sendingOrca }
            if r.state(c.id)?.phase == .failed { throw HubError(message: r.state(c.id)?.error ?? "发送失败") }
            return ["sent": true, "message": info.running ? "已发出；AI 正在跑，这条会排队" : "已发出"]
        case "stop":
            let it = try await find(), c = try shell(it)
            let r = ReplyStore.shared
            await r.refresh(c)
            guard r.info[c.id]?.route.canReply == true else { throw HubError(message: "灵基没开，停不了") }
            if let d = dryRun("run.stop", ["id": it.id]) { return d }
            r.lingeeStop(c)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if r.state(c.id)?.phase == .failed { throw HubError(message: r.state(c.id)?.error ?? "停止失败") }
            return ["stopped": true]
        case "allow":
            let it = try await find(), c = try shell(it)
            let pid = try need(a, "perm", "授权请求编号，run perms 里的 id")
            let reply: LingeePermReply = (str(a, "reply") ?? "once") == "reject" ? .reject : .once
            let r = ReplyStore.shared
            await r.refresh(c)
            guard let p = r.info[c.id]?.perms.first(where: { $0.id == pid }) else { throw HubError(message: "没找到这个授权请求，可能已经处理过了") }
            if let d = dryRun("run.allow", ["id": it.id, "perm": pid, "reply": reply.rawValue]) { return d }
            r.lingeeAnswer(c, p, reply)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if r.state(c.id)?.phase == .failed { throw HubError(message: r.state(c.id)?.error ?? "回答失败") }
            return ["answered": true, "reply": reply == .once ? "允许这一次" : "拒绝"]
        default: throw unknown("run", cmd, "list messages perms send stop allow")
        }
    }

    // MARK: 动作
    static func action(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let st = ActionStore.shared
        func card() throws -> ActionCard {
            let id = try need(a, "id", "动作编号，action list 里的 id")
            st.reload()
            guard let c = st.cards.first(where: { $0.id == id }) ?? st.cards.first(where: { $0.name == id }) else { throw HubError(message: "没找到动作 \(id)") }
            return c
        }
        switch cmd {
        case "list":
            st.reload()
            return ["actions": st.cards.map { c in
                var j: [String: Any] = ["id": c.id, "name": c.name, "mode": c.isScript ? "直接跑脚本" : "交给 AI", "writes": c.writes,
                                        "what": String((c.isScript ? c.script : c.prompt).prefix(300)),
                                        "params": c.params.map { p in ["key": p.key, "label": p.label, "kind": p.kind, "options": p.options ?? [], "default": p.defaultValue ?? "", "required": p.required ?? false] as [String: Any] }]
                if let r = st.latest(c) { j["latest"] = runJSON(r, full: false) }
                return j
            }] as [String: Any]
        case "run":
            let c = try card()
            var v: [String: String] = [:]
            if let ps = a["param"] as? [String] {
                for p in ps {
                    guard let eq = p.firstIndex(of: "=") else { throw HubError(message: "参数要写成 名字=值：\(p)") }
                    v[String(p[..<eq]).trimmingCharacters(in: .whitespaces)] = String(p[p.index(after: eq)...])
                }
            }
            for p in c.params where v[p.key] == nil {
                if let d = p.defaultValue, !d.isEmpty { v[p.key] = d }
                else if p.required == true { throw HubError(message: "动作「\(c.name)」缺参数 \(p.key)（\(p.label)）") }
                else { v[p.key] = "" }
            }
            let rid = st.run(c, values: v)
            let w = Double(int(a, "wait", 0))
            if w > 0 { await wait(min(w, 900)) { !(st.run(byId: rid)?.isRunning ?? false) } }
            guard let r = st.run(byId: rid) else { throw HubError(message: "执行记录不见了") }
            return ["run": runJSON(r, full: true)]
        case "status":
            let rid = try need(a, "run", "执行编号")
            guard let r = st.run(byId: rid) else { throw HubError(message: "没找到执行 \(rid)") }
            return ["run": runJSON(r, full: true)]
        case "stop":
            let rid = try need(a, "run", "执行编号")
            guard let r = st.run(byId: rid), r.isRunning else { throw HubError(message: "这次执行没在跑") }
            st.stop(rid)
            return ["stopped": rid]
        case "create":
            var d = ActionDraft()
            if let s = str(a, "script") {
                d.mode = "script"; d.text = s
                d.name = str(a, "name") ?? ActionGen.scriptName(s)
                d.ask = str(a, "ask") ?? ""
                d.icon = ActionGen.icon(s, script: true)
            } else if let p = str(a, "prompt") {
                d.mode = "ai"; d.text = p
                d.name = str(a, "name") ?? ActionGen.aiName(p)
                d.ask = str(a, "ask") ?? ""
                d.tools = Set(ActionGen.aiTools(p))
                d.icon = ActionGen.icon(p, script: false)
            } else {
                let ask = try need(a, "ask", "一句话说想做什么；或者直接给 --script / --prompt")
                d.ask = ask
                d.apply(await ActionGen.generate(ask))
                if let n = str(a, "name") { d.name = n }
            }
            if let cwd = str(a, "cwd") { d.cwd = cwd }
            d.syncParams()
            d.autoWrites()
            if let p = d.problem { throw HubError(message: p) }
            let c = st.create(d)
            return ["created": ["id": c.id, "name": c.name, "mode": c.isScript ? "直接跑脚本" : "交给 AI", "what": c.isScript ? c.script : c.prompt,
                                "params": c.params.map(\.key), "writes": c.writes, "verdict": d.verdict]]
        case "delete":
            let c = try card()
            if let e = st.deleteCard(c) { throw HubError(message: e) }
            return ["deleted": c.id, "name": c.name]
        default: throw unknown("action", cmd, "list run status stop create delete")
        }
    }

    static func runJSON(_ r: ActionRun, full: Bool) -> [String: Any] {
        var j: [String: Any] = ["runId": r.id, "action": r.cardName, "status": ["running": "执行中", "ok": "做完了", "failed": "没成功", "needsReply": "做完了，最后在问你"][r.status] ?? r.status,
                                "summary": r.summary, "startedAt": ts(r.startedAt), "endedAt": ts(r.endedAt)]
        if full { j["output"] = String(r.fullText.prefix(4000)); j["values"] = r.values }
        return j
    }

    // MARK: 云之家
    static func yzj(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let y = YzjStore.shared
        switch cmd {
        case "summary": return yzjJSON(y, limit: int(a, "limit", 20))
        case "refresh":
            await wait(300) { !y.refreshing }
            y.refresh()
            await wait(600) { !y.refreshing }
            if let i = y.issue { throw HubError(message: i.text) }
            return yzjJSON(y, limit: int(a, "limit", 20))
        default: throw unknown("yzj", cmd, "summary refresh")
        }
    }

    static func yzjJSON(_ y: YzjStore, limit: Int) -> [String: Any] {
        var j: [String: Any] = ["updated": ts(y.updated), "atMe": y.atMeCount, "refreshing": y.refreshing, "problem": y.issue?.text ?? "", "note": y.aiNote ?? ""]
        if let d = y.digest {
            j["digest"] = ["todo": d.todo.map { ["who": $0.who, "what": $0.what, "place": $0.place] }, "info": d.info, "rest": d.rest] as [String: Any]
        }
        j["chats"] = y.sorted.prefix(limit).map { c in
            ["name": c.name, "unread": c.unread, "atMe": c.atMe, "needReply": c.needReply, "summary": c.summary ?? c.lastText, "lastTime": c.lastTime, "muted": c.isMuted] as [String: Any]
        }
        return j
    }
}

// MARK: - 测试用：NOTCH_HUB_ONLY=1 时不显示小龙，只开后台入口（必须同时把 NOTCH_HOME 指到临时目录）

@MainActor
enum HubOnly {
    static var requested: Bool { ProcessInfo.processInfo.environment["NOTCH_HUB_ONLY"] == "1" }
    static func run() {
        guard ProcessInfo.processInfo.environment["NOTCH_HOME"] != nil else {
            print("[hub] 要先把 NOTCH_HOME 指到测试目录"); exit(2)
        }
        ActionStore.shared.quiet = true
        TopicStore.shared.paused = true
        if let e = HubServer.shared.start() { print("[hub] 起不来：\(e)"); exit(1) }
        PendingStore.shared.reload()
        print("[hub] ready " + HubPaths.socket); fflush(stdout)
    }
}
