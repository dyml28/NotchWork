import Foundation
import SwiftUI

// MARK: - 「工作项」页签：主人要跟进度的 Linky 工作项 + 工作项 bot 给的进度判断
// 只有主人点「同步」才跑（不定时）。同步分两步：
//   1. 脚本 bin/workitems.py 只读地查 Linky：处理人是主人的 + 主人创建的，去重、去掉已结束的，每条再查流转、评论、关联、Build 任务，写 workitems/facts.json
//   2. 工作项 bot（说明文件 assistant/helpers/issue.md）判断每条的进度：走「助手」现在用的底层（Kiro / 灵基），每批十几条开一个会话，只输出 JSON，不跑命令
// 结果存 <数据目录>/workitems/result.json：平时打开页签显示上次的结果和同步时间。失败时旧结果留着，页签上写原因。
// 页签和工作项 bot 是「负责」关系：bot 在助手里也能被总管和别的 bot 叫（notchctl issue …）。

struct WorkItem: Codable, Identifiable, Equatable {
    var id: String
    var code: String
    var title: String
    var type: String
    var typeName: String
    var workspace: String
    var status: String
    var statusCategory: String
    /// 我处理（处理人是主人）
    var mine: Bool
    /// 我提的（创建人是主人）
    var created: Bool
    var url: String
    /// 工作项 bot 的结论：已完成 / 开发中 / 未开始 / 判断不了
    var verdict: String
    var reason: String
}

struct WorkItemsResult: Codable, Equatable {
    var syncedAt: Date
    var items: [WorkItem]
    /// 两种查法合起来一共多少条（含已结束的）
    var total: Int
    /// 去掉的已结束的：状态名 → 条数
    var excluded: [String: Int]
    var notes: [String]
    var backend: String
}

enum WorkItemFiles {
    static var dir: String { (Paths.home as NSString).appendingPathComponent("workitems") }
    static var facts: String { (dir as NSString).appendingPathComponent("facts.json") }
    static var result: String { (dir as NSString).appendingPathComponent("result.json") }
    static var progress: String { (dir as NSString).appendingPathComponent("progress.txt") }
    static var script: String { (Paths.home as NSString).appendingPathComponent("bin/workitems.py") }
}

/// 工作项 bot 判断进度：拼提示词、解析它交回的 JSON
enum WorkItemJudge {
    static let verdicts = ["已完成", "开发中", "未开始", "判断不了"]
    /// 页签上的排列顺序：要关注的在前
    static let order = ["开发中", "未开始", "判断不了", "已完成"]
    static let batchSize = 15
    static let parallel = 3
    static let timeout: TimeInterval = 600

    /// 怎么判断：工作项 bot 的说明正文；能力用法单独放在 assistant/caps/issue.md 时（bot 定义只剩文件头），也把那份带上
    static func rules(_ spec: HelperSpec?) -> String {
        var parts: [String] = []
        if let b = spec?.body.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty { parts.append(b) }
        let capFile = ((AssistFiles.dir as NSString).appendingPathComponent("caps") as NSString).appendingPathComponent("issue.md")
        if !parts.joined().contains("怎么判断进度"), var t = try? String(contentsOfFile: capFile, encoding: .utf8) {
            let l = t.components(separatedBy: "\n")
            if l.first?.trimmingCharacters(in: .whitespaces) == "---", let e = l.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                t = l[(e + 1)...].joined(separator: "\n")
            }
            parts.append(AssistFiles.fill(t.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return parts.joined(separator: "\n\n")
    }

    static func system(_ spec: HelperSpec?) -> String {
        let name = spec?.name ?? "工作项 bot"
        return """
        【桌宠助手 · \(name)】你是桌宠「个人工作台」里的 \(name)。主人在「工作项」页签点了「同步」：桌宠已经用脚本只读地查好了 Linky 里的记录（下面每行一条工作项的事实），现在请你判断每条的进度。
        规则：
        - 不要运行任何命令，不要读写文件，不要叫别的 bot，不要用子代理，不要运行 worktrack，不要登记对话跟进。只根据给你的事实判断。
        - 每条给一个结论，只能是：已完成、开发中、未开始、判断不了；再给一句大白话理由（二三十个字，说依据，不要字段名和英文键）。
        - 只输出一个 JSON 对象，不要任何别的文字，也不要代码围栏：{"items":[{"code":"编号","verdict":"结论","reason":"理由"}]}，给到的每一条都要有。

        以下是你的说明（怎么判断以「怎么判断进度」为准）：

        \(rules(spec))
        """
    }

    /// 给 AI 看的事实：去掉网页地址、内部编号这类判断用不上的
    static func compact(_ f: [String: Any]) -> String {
        var d = f
        for k in ["id", "url", "workspaceId", "type", "statusCategory"] { d[k] = nil }
        d["roles"] = [(f["mine"] as? Bool) == true ? "我处理" : nil, (f["created"] as? Bool) == true ? "我提的" : nil].compactMap { $0 }
        d["mine"] = nil; d["created"] = nil
        for (k, v) in d { if let a = v as? [Any], a.isEmpty { d[k] = nil } }
        guard let j = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: j, as: UTF8.self)
    }

    static func task(_ batch: [[String: Any]]) -> String {
        "这一批 \(batch.count) 条（每行一条，JSON）：\n" + batch.map(compact).joined(separator: "\n")
    }

    /// 从 AI 的回答里取出结论；认不出的结论丢掉（那条按「AI 没给结论」处理）
    static func parse(_ text: String) -> [String: (verdict: String, reason: String)] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let a = t.firstIndex(of: "{"), let z = t.lastIndex(of: "}"), a < z,
              let j = try? JSONSerialization.jsonObject(with: Data(t[a...z].utf8)) as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return [:] }
        var out: [String: (String, String)] = [:]
        for x in items {
            guard let c = (x["code"] as? String)?.trimmingCharacters(in: .whitespaces), !c.isEmpty,
                  let v = (x["verdict"] as? String)?.trimmingCharacters(in: .whitespaces) else { continue }
            let verdict = verdicts.first { v.contains($0) } ?? ""
            guard !verdict.isEmpty else { continue }
            out[c] = (verdict, ((x["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    /// 把查到的事实和 AI 的结论合成页签上的一条
    static func merge(_ f: [String: Any], _ v: (verdict: String, reason: String)?, missing: String) -> WorkItem {
        func s(_ k: String) -> String { (f[k] as? String) ?? "" }
        return WorkItem(id: s("id").isEmpty ? s("code") : s("id"), code: s("code"), title: s("title"), type: s("type"), typeName: s("typeName"),
                        workspace: s("workspace"), status: s("status"), statusCategory: s("statusCategory"),
                        mine: (f["mine"] as? Bool) ?? false, created: (f["created"] as? Bool) ?? false, url: s("url"),
                        verdict: v?.verdict ?? "判断不了", reason: v.map { $0.reason.isEmpty ? "（没写理由）" : $0.reason } ?? missing)
    }
}

@MainActor
final class WorkItemStore: ObservableObject {
    static let shared = WorkItemStore()

    @Published private(set) var result: WorkItemsResult?
    @Published private(set) var syncing = false
    /// 同步到哪一步了（同步中显示）
    @Published private(set) var phase = ""
    @Published private(set) var startedAt: Date?
    /// 上次同步失败的原因（成功后清掉）
    @Published private(set) var error: String?

    /// 测试用：替代真的 AI 判断（不连底层）
    var fakeJudge: (([[String: Any]]) async -> [String: (verdict: String, reason: String)])?

    private var querying = false

    init() { load() }

    var items: [WorkItem] { result?.items ?? [] }
    func count(_ verdict: String) -> Int { items.filter { $0.verdict == verdict }.count }
    func item(_ code: String) -> WorkItem? { items.first { $0.code.caseInsensitiveCompare(code) == .orderedSame } }

    // MARK: 存取
    private func load() {
        guard let d = FileManager.default.contents(atPath: WorkItemFiles.result) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        result = try? dec.decode(WorkItemsResult.self, from: d)
    }
    private func save() {
        guard let r = result else { return }
        try? FileManager.default.createDirectory(atPath: WorkItemFiles.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        if let b = try? enc.encode(r) { try? b.write(to: URL(fileURLWithPath: WorkItemFiles.result), options: .atomic) }
    }

    /// 同步时查到的一条的完整事实（notchctl issue show 用）
    func facts(_ code: String) -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: WorkItemFiles.facts),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return nil }
        return items.first { (($0["code"] as? String) ?? "").caseInsensitiveCompare(code) == .orderedSame }
    }

    // MARK: 同步
    /// 点「同步」：正在同步就不重复跑
    func sync() {
        guard !syncing else { return }
        syncing = true; startedAt = Date(); phase = "正在查 Linky…"
        Task {
            await self.run()
            self.syncing = false; self.phase = ""; self.startedAt = nil
        }
    }

    private func run() async {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: WorkItemFiles.dir, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: WorkItemFiles.progress)
        guard fm.fileExists(atPath: WorkItemFiles.script) else {
            error = "同步失败：缺少查询脚本 bin/workitems.py，重新跑一次 install.sh"; return
        }
        // 1) 脚本查 Linky；进展写在 progress.txt，边跑边显示
        querying = true
        Task { @MainActor in
            while self.querying {
                if let p = try? String(contentsOfFile: WorkItemFiles.progress, encoding: .utf8), !p.isEmpty { self.phase = p }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        let o = await ActionProc.run("/usr/bin/python3", [WorkItemFiles.script, "collect", "--out", WorkItemFiles.dir],
                                     cwd: WorkItemFiles.dir, env: ActionProc.env(), timeout: 900)
        querying = false
        try? fm.removeItem(atPath: WorkItemFiles.progress)
        if o.timedOut { error = "同步失败：查 Linky 超过 15 分钟没查完，已停止"; return }
        if o.code != 0 {
            let out = String(decoding: o.out, as: UTF8.self)
            let msg = (try? JSONSerialization.jsonObject(with: Data((out.split(separator: "\n").last.map(String.init) ?? "").utf8)) as? [String: Any])?["error"] as? String
            error = "同步失败：" + (msg ?? String(String(decoding: o.err, as: UTF8.self).suffix(200)).trimmingCharacters(in: .whitespacesAndNewlines))
            return
        }
        guard let d = fm.contents(atPath: WorkItemFiles.facts),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let facts = j["items"] as? [[String: Any]] else {
            error = "同步失败：查询脚本没写出结果"; return
        }
        // 2) 工作项 bot 判断
        var verdicts: [String: (verdict: String, reason: String)] = [:]
        var judgeError: String? = nil
        var used = ""
        if !facts.isEmpty {
            if let fake = fakeJudge {
                phase = "工作项 bot 在判断进度…"
                verdicts = await fake(facts); used = "测试"
            } else {
                let r = await judge(facts)
                verdicts = r.verdicts; judgeError = r.error; used = r.backend
            }
        }
        let missing = judgeError.map { "工作项 bot 没判断成：" + $0 } ?? "工作项 bot 这条没给结论"
        let items = facts.map { WorkItemJudge.merge($0, verdicts[($0["code"] as? String) ?? ""], missing: missing) }
        let order = WorkItemJudge.order
        let sorted = items.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.verdict) ?? 9, ib = order.firstIndex(of: b.element.verdict) ?? 9
            return ia != ib ? ia < ib : a.offset < b.offset
        }.map(\.element)
        result = WorkItemsResult(syncedAt: Date(), items: sorted, total: (j["total"] as? Int) ?? items.count,
                                 excluded: (j["excluded"] as? [String: Int]) ?? [:], notes: (j["notes"] as? [String]) ?? [], backend: used)
        save()
        let missed = facts.count - verdicts.count
        error = judgeError.map { "Linky 已同步，但工作项 bot 没判断成：" + $0 }
            ?? (missed > 0 ? "工作项 bot 有 \(missed) 条没给结论，这几条标成了「判断不了」" : nil)
    }

    // MARK: 交给工作项 bot（走「助手」现在用的底层）
    private func judge(_ facts: [[String: Any]]) async -> (verdicts: [String: (verdict: String, reason: String)], error: String?, backend: String) {
        let pick = AssistBackend.available.contains(AssistantStore.shared.backend) ? AssistantStore.shared.backend : AssistBackend.available.first
        guard let b = pick else { return ([:], "没有能用的 AI 底层（Kiro / 灵基）：到「设置 → 外部工具」装好并打开", "") }
        let spec = AssistFiles.load("issue")
        let sys = WorkItemJudge.system(spec)
        let batches = stride(from: 0, to: facts.count, by: WorkItemJudge.batchSize).map { Array(facts[$0..<min($0 + WorkItemJudge.batchSize, facts.count)]) }
        let conn = ACPConn(b)
        let texts = TextBox()
        conn.onUpdate = { sid, u in
            if (u["sessionUpdate"] as? String) == "agent_message_chunk", let t = (u["content"] as? [String: Any])?["text"] as? String { texts.v[sid, default: ""] += t }
        }
        // 判断这一步不该跑任何命令：底层要跑就一律拒绝
        conn.onPermission = { r in r.options.first { $0.kind == "reject_once" }?.id ?? "reject_once" }
        do {
            try FileManager.default.createDirectory(atPath: AssistFiles.work, withIntermediateDirectories: true)
            try conn.start(cwd: AssistFiles.work)
            try await conn.initialize()
        } catch {
            conn.stop()
            return ([:], (error as? ACPError)?.message ?? error.localizedDescription, b.label)
        }
        defer { conn.stop() }
        var all: [String: (verdict: String, reason: String)] = [:]
        var errs: [String] = []
        var finished = 0
        phase = "\(spec?.name ?? "工作项 bot") 在判断进度（0/\(batches.count) 批，用 \(b.label)）"
        func one(_ batch: [[String: Any]]) async -> ([String: (verdict: String, reason: String)], String?) {
            var lastErr: String? = nil
            for _ in 0..<2 {   // 一批没认出结果就换个新会话再试一次
                do {
                    let sid = try await conn.newSession(cwd: AssistFiles.work, system: sys)
                    texts.v[sid] = ""
                    let p = (conn.systemPromptInSession ? "" : sys + "\n\n") + WorkItemJudge.task(batch)
                    _ = try await conn.prompt(sid, p, timeout: WorkItemJudge.timeout)
                    conn.close(sid)
                    let v = WorkItemJudge.parse(texts.v[sid] ?? "")
                    texts.v[sid] = nil
                    if !v.isEmpty { return (v, nil) }
                    lastErr = "交回的不是预期的格式"
                } catch {
                    var m = (error as? ACPError)?.message ?? error.localizedDescription
                    if m.contains("秒没回应") { m = "超过 \(Int(WorkItemJudge.timeout / 60)) 分钟没判断完" }
                    lastErr = m
                    if !conn.alive { break }
                }
            }
            return ([:], lastErr)
        }
        await withTaskGroup(of: ([String: (verdict: String, reason: String)], String?).self) { g in
            var next = 0
            func add() {
                guard next < batches.count else { return }
                let batch = batches[next]; next += 1
                g.addTask { @MainActor in await one(batch) }
            }
            for _ in 0..<WorkItemJudge.parallel { add() }
            for await (v, e) in g {
                all.merge(v) { a, _ in a }
                if let e { errs.append(e) }
                finished += 1
                phase = "\(spec?.name ?? "工作项 bot") 在判断进度（\(finished)/\(batches.count) 批，用 \(b.label)）"
                add()
            }
        }
        let err: String? = all.isEmpty ? (errs.first ?? "没有交回结果") : nil
        return (all, err, b.label)
    }

    /// 截图用：直接放一份结果
    func setDemo(_ r: WorkItemsResult?, syncing s: Bool = false, phase p: String = "", error e: String? = nil) {
        result = r; syncing = s; phase = p; error = e; startedAt = s ? Date().addingTimeInterval(-42) : nil
    }

    /// 测试用：等同步做完
    func waitIdle(_ timeout: TimeInterval) async -> Bool { await Hub.wait(timeout) { !self.syncing } }

    /// notchctl issue list 的一条
    static func json(_ i: WorkItem) -> [String: Any] {
        ["code": i.code, "title": i.title, "typeName": i.typeName, "status": i.status, "workspace": i.workspace,
         "mine": i.mine, "created": i.created, "verdict": i.verdict, "reason": i.reason, "url": i.url]
    }

    func statusJSON() -> [String: Any] {
        var o: [String: Any] = ["syncing": syncing, "count": items.count]
        if syncing { o["phase"] = phase }
        if let e = error { o["error"] = e }
        if let r = result {
            o["syncedAt"] = Hub.ts(r.syncedAt)
            o["counts"] = Dictionary(uniqueKeysWithValues: WorkItemJudge.verdicts.map { ($0, count($0)) })
            o["excluded"] = r.excluded
            o["notes"] = r.notes
        } else { o["syncedAt"] = "" ; o["message"] = "还没同步过：用 issue sync 同步一次" }
        return o
    }
}

/// 各判断会话交回的文字（会话编号 → 文字）
@MainActor final class TextBox { var v: [String: String] = [:] }

// MARK: - notchctl issue …
extension Hub {
    static func issue(_ cmd: String, _ a: [String: Any]) async throws -> Any {
        let s = WorkItemStore.shared
        switch cmd {
        case "list":
            var o = s.statusJSON()
            var l = s.items
            if let v = str(a, "verdict") { l = l.filter { $0.verdict == v } }
            if flag(a, "mine") { l = l.filter { $0.mine } }
            if flag(a, "created") { l = l.filter { $0.created } }
            o["items"] = l.map(WorkItemStore.json)
            return o
        case "show":
            let c = try need(a, "code", "工作项编号，如 US-2026-000101")
            guard let it = s.item(c) else { throw HubError(message: "上次同步的结果里没有 \(c)：先 issue list 看编号，或 issue sync 重新同步") }
            var o = WorkItemStore.json(it)
            if let f = s.facts(c) {
                for k in ["desc", "dates", "relations", "artifacts", "transitions", "comments", "build", "warnings", "assignee", "creator", "createdAt", "updatedAt"] where f[k] != nil { o[k] = f[k] }
            }
            return o
        case "sync":
            let already = s.syncing
            s.sync()
            let wait = TimeInterval(int(a, "wait", 0))
            if wait > 0 { await s.waitIdle(min(wait, 1100)) }
            var o = s.statusJSON()
            o["started"] = !already
            if already { o["message"] = "已经在同步了，没有重复跑" }
            if wait > 0, !s.syncing { o["items"] = s.items.map(WorkItemStore.json) }
            return o
        default: throw unknown("issue", cmd, "list show sync")
        }
    }
}
