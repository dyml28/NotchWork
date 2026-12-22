import Foundation
import SwiftUI

// MARK: - 「工作项」页签：主人要跟进度的 Linky 工作项 + 工作项 bot 给的进度判断
// 只有主人点「同步」才跑（不定时）。同步分两步：
//   1. 脚本 bin/workitems.py 只读地查 Linky：处理人是主人的 + 主人创建的，去重、去掉已结束的，每条再查流转、评论、关联、Build 任务，写 workitems/facts.json
//   2. 工作项 bot 在同一轮里判断每条的进度，没做完的再打信心分（AI 能不能直接自动化做完，五项共 100 分；规则在 assistant/caps/issue.md）：
//      走「助手」现在用的底层（Kiro / 灵基），只送上次没判断过或 Linky 里有变化的（按事实算的指纹对比），每批 25 条开一个会话，只输出 JSON，不跑命令
// 结果存 <数据目录>/workitems/result.json：平时打开页签显示上次的结果和同步时间。失败时旧结果留着，页签上写原因。
// 一键执行：分数达到阈值（设置里改，默认 80）的，点按钮用 bin/workitems.py launch 建 Build 任务并让本机 Build 执行；这是唯一写 Linky 的操作。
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
    /// 信心分 0–100（AI 能不能直接做完并验证通过）；已完成的、没评成的是 nil
    var score: Int? = nil
    /// 一句话结论：能不能交给 AI 直接做、卡在哪
    var summary: String? = nil
    /// 要补的信息（最多 3 条）
    var needs: [String]? = nil
    /// 五项得分，顺序同 WorkItemJudge.dims
    var dims: [Int]? = nil
    /// 依据要点（最多 3 条）
    var basis: [String]? = nil
    /// 这次判断用的事实的指纹：下次同步事实没变就沿用，不再交给 AI
    var fp: String? = nil
    var workspaceId: String? = nil
    /// 一键执行的情况
    var launch: WorkItemLaunch? = nil
    /// Linky 里最近一次更新的时间（「yyyy-MM-dd HH:mm」，同步时查到的）
    var updatedAt: String? = nil
    /// 已完成的：工作项 bot 看代码有没有提交 / 合入（true 上了，false 看不出上没上；以前判断的没有这项 = nil）
    var landed: Bool? = nil

    /// 这条已经过 AI 判断（不是「没给结论」占位）
    var judged: Bool { fp != nil }
    /// 自动归档：已完成、代码上了（bot 没明说没上），并且 Linky 里超过 7 天没有任何处理。
    /// 每次按当前数据算，不单独存：之后再有处理（更新时间变新）或结论变回没做完，就自动回到列表
    func archived(now: Date = Date()) -> Bool {
        guard verdict == "已完成", landed != false, let u = updatedAt, let d = WorkItemJudge.dayFmt.date(from: u) else { return false }
        return now.timeIntervalSince(d) > WorkItemJudge.archiveDays * 86400
    }
    /// 搜索：标题或编号里有这些字（不分大小写）
    func matches(_ q: String) -> Bool {
        let t = q.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || title.localizedCaseInsensitiveContains(t) || code.localizedCaseInsensitiveContains(t)
    }
    func ready(_ threshold: Int) -> Bool { verdict != "已完成" && (score ?? -1) >= threshold }
    func lacking(_ threshold: Int) -> Bool { verdict != "已完成" && score != nil && (score ?? 0) < threshold }
}

struct WorkItemLaunch: Codable, Equatable {
    var at: Date
    /// 发起中 / 已发起 / 失败
    var state: String
    /// Build 任务编号（T…）
    var task: String = ""
    /// 现在到哪个阶段了
    var progress: String = ""
    var error: String = ""
    var checkedAt: Date? = nil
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
    /// 这次交给 AI 判断了几条、沿用上次的几条、开了几个会话、用了多少秒
    var judgedNow: Int? = nil
    var reused: Int? = nil
    var sessions: Int? = nil
    var seconds: Int? = nil
}

enum WorkItemFiles {
    static var dir: String { (Paths.home as NSString).appendingPathComponent("workitems") }
    static var facts: String { (dir as NSString).appendingPathComponent("facts.json") }
    static var result: String { (dir as NSString).appendingPathComponent("result.json") }
    static var progress: String { (dir as NSString).appendingPathComponent("progress.txt") }
    static var script: String { (Paths.home as NSString).appendingPathComponent("bin/workitems.py") }
}

/// 一条的 AI 结论
struct WorkItemJudgement: Equatable {
    var verdict: String
    var reason: String
    var score: Int? = nil
    var summary: String = ""
    var needs: [String] = []
    var dims: [Int]? = nil
    var basis: [String] = []
    /// 已完成的：代码有没有提交 / 合入
    var landed: Bool? = nil
}

/// 工作项 bot 判断进度 + 打信心分：拼提示词、解析它交回的 JSON
enum WorkItemJudge {
    static let verdicts = ["已完成", "开发中", "未开始", "判断不了"]
    /// 每个工作区里的排列顺序：要做的在前，已完成的放最后
    static let order = ["开发中", "未开始", "判断不了", "已完成"]
    /// 已完成、代码上了、超过这么多天没处理的自动归档
    static let archiveDays: Double = 7
    static let dayFmt: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    /// 五项和各自满分
    static let dims: [(name: String, max: Int)] = [("目标与结果", 25), ("技术完成路径", 25), ("关键依赖", 20), ("范围与风险", 15), ("可验证性", 15)]
    static let batchSize = 25
    static let parallel = 3
    static let timeout: TimeInterval = 900
    static let thresholdKey = "workItemThreshold"
    /// 一键执行阈值：设置里改，默认 80
    static var testThreshold: Int?
    static var threshold: Int {
        if let t = testThreshold { return t }
        let v = UserDefaults.standard.object(forKey: thresholdKey) as? Int ?? 80
        return min(100, max(0, v))
    }

    /// 怎么判断、怎么打分：工作项能力的说明（assistant/caps/issue.md），再加上主人给这个 bot 写的负责的事项
    static func rules(_ spec: HelperSpec?) -> String {
        var parts: [String] = []
        if let b = spec?.brief.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty { parts.append("你负责的事：" + b) }
        parts.append(AssistCaps.usage("issue"))
        return parts.joined(separator: "\n\n")
    }

    static func system(_ spec: HelperSpec?) -> String {
        let name = spec?.name ?? "工作项 bot"
        return """
        【桌宠助手 · \(name)】你是桌宠「\(appName)」里的 \(name)。主人在「工作项」页签点了「同步」：桌宠已经用脚本只读地查好了 Linky 里的记录（下面每行一条工作项的事实），现在请你一次判断这一批：每条做到哪了；没做完的（不是「已完成」）再按「怎么打信心分」打分。
        规则：
        - 不要运行任何命令，不要读写文件，不要叫别的 bot，不要用子代理，不要运行 worktrack，不要登记对话跟进。只根据给你的事实判断。
        - verdict 只能是：已完成、开发中、未开始、判断不了；reason 是进度依据，一句大白话。
        - 不是「已完成」的：dims 是五项得分的整数数组，顺序固定为 目标与结果(25)、技术完成路径(25)、关键依赖(20)、范围与风险(15)、可验证性(15)；score 是总分（五项之和，有重大歧义或解决不了的关键依赖时最高 79）；summary 一句话结论；needs 要补的信息最多 3 条（够了就空数组）；basis 依据最多 3 条，每条十几个字。「已完成」的这几项都不给，只多给一个 landed：记录里能看出代码已经提交或合入（写了合入、推送、提交号，Build 任务成功结束，或状态到了提测完成、修复完成这类开发做完的状态）给 true，看不出代码上没上给 false。
        - 写给主人看的文字都用大白话，短，不要字段名和英文键。
        - 只输出一个 JSON 对象，不要任何别的文字，也不要代码围栏：{"items":[{"code":"编号","verdict":"结论","reason":"依据","score":82,"dims":[22,20,16,12,12],"summary":"一句话","needs":["…"],"basis":["…"]},{"code":"编号","verdict":"已完成","reason":"依据","landed":true}]}，给到的每一条都要有。

        以下是你的说明：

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

    /// 事实的指纹：状态、描述、流转、评论、Build 任务……有一样变了，指纹就变（稳定的 FNV-1a，跨次启动一样）
    static func fingerprint(_ f: [String: Any]) -> String {
        var d = f
        d["updatedAt"] = nil   // 修改时间单独变（比如别人改了无关字段）不算；真变化会体现在别的事实里
        var h: UInt64 = 0xcbf29ce484222325
        for b in compact(d).utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func task(_ batch: [[String: Any]]) -> String {
        "这一批 \(batch.count) 条（每行一条，JSON）：\n" + batch.map(compact).joined(separator: "\n")
    }

    private static func strings(_ v: Any?, _ n: Int) -> [String] {
        ((v as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(n).map { $0 }
    }

    /// 从 AI 的回答里取出结论；认不出的结论丢掉（那条按「AI 没给结论」处理）。分数按五项满分夹住，总分不超过五项之和
    static func parse(_ text: String) -> [String: WorkItemJudgement] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let a = t.firstIndex(of: "{"), let z = t.lastIndex(of: "}"), a < z,
              let j = try? JSONSerialization.jsonObject(with: Data(t[a...z].utf8)) as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return [:] }
        var out: [String: WorkItemJudgement] = [:]
        for x in items {
            guard let c = (x["code"] as? String)?.trimmingCharacters(in: .whitespaces), !c.isEmpty,
                  let v = (x["verdict"] as? String)?.trimmingCharacters(in: .whitespaces) else { continue }
            let verdict = verdicts.first { v.contains($0) } ?? ""
            guard !verdict.isEmpty else { continue }
            var r = WorkItemJudgement(verdict: verdict, reason: ((x["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            if verdict != "已完成" {
                let raw = ((x["dims"] as? [Any]) ?? []).map { ($0 as? NSNumber)?.intValue ?? Int("\($0)") ?? -1 }
                if raw.count == dims.count, raw.allSatisfy({ $0 >= 0 }) {
                    let d = zip(raw, dims).map { min($0, $1.max) }
                    let sum = d.reduce(0, +)
                    r.dims = d
                    r.score = min(sum, (x["score"] as? NSNumber)?.intValue ?? sum)
                } else if let sc = (x["score"] as? NSNumber)?.intValue {
                    r.score = min(100, max(0, sc))
                }
                r.summary = ((x["summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                r.needs = strings(x["needs"], 3)
                r.basis = strings(x["basis"], 3)
            } else {
                r.landed = (x["landed"] as? Bool) ?? true   // 没说就按已完成的定义（实现已落地）算上了；以后同步也不会因为缺这一项反复重判
            }
            out[c] = r
        }
        return out
    }

    /// 把查到的事实和 AI 的结论合成页签上的一条；没给结论的标判断不了，写明原因
    static func merge(_ f: [String: Any], _ v: WorkItemJudgement?, missing: String) -> WorkItem {
        func s(_ k: String) -> String { (f[k] as? String) ?? "" }
        var it = WorkItem(id: s("id").isEmpty ? s("code") : s("id"), code: s("code"), title: s("title"), type: s("type"), typeName: s("typeName"),
                          workspace: s("workspace"), status: s("status"), statusCategory: s("statusCategory"),
                          mine: (f["mine"] as? Bool) ?? false, created: (f["created"] as? Bool) ?? false, url: s("url"),
                          verdict: v?.verdict ?? "判断不了", reason: v.map { $0.reason.isEmpty ? "（没写依据）" : $0.reason } ?? missing)
        it.workspaceId = s("workspaceId").isEmpty ? nil : s("workspaceId")
        it.updatedAt = s("updatedAt").isEmpty ? nil : s("updatedAt")
        if let v {
            it.landed = v.verdict == "已完成" ? v.landed : nil
            it.score = v.score; it.dims = v.dims
            it.summary = v.summary.isEmpty ? nil : v.summary
            it.needs = v.needs.isEmpty ? nil : v.needs
            it.basis = v.basis.isEmpty ? nil : v.basis
            it.fp = fingerprint(f)
        }
        return it
    }

    /// 上次的结论原样接到这次查到的事实上（事实没变，只更新标题、状态这类展示用的）
    static func reuse(_ old: WorkItem, _ f: [String: Any]) -> WorkItem {
        var it = merge(f, nil, missing: "")
        it.verdict = old.verdict; it.reason = old.reason; it.score = old.score; it.summary = old.summary
        it.needs = old.needs; it.dims = old.dims; it.basis = old.basis; it.fp = old.fp; it.landed = old.landed
        return it
    }

    static func wsName(_ i: WorkItem) -> String { i.workspace.trimmingCharacters(in: .whitespaces).isEmpty ? "没写工作区" : i.workspace }

    /// 按工作区分组：没做完的条数多的组在前（已完成的不算，一样多再看总条数、名字），组内保持 sort 排好的顺序
    static func groups(_ items: [WorkItem]) -> [(workspace: String, list: [WorkItem])] {
        var names: [String] = []
        var by: [String: [WorkItem]] = [:]
        for i in items {
            let w = wsName(i)
            if by[w] == nil { names.append(w) }
            by[w, default: []].append(i)
        }
        return names.map { ($0, by[$0] ?? []) }.sorted { a, b in
            let ua = a.list.filter { $0.verdict != "已完成" }.count, ub = b.list.filter { $0.verdict != "已完成" }.count
            if ua != ub { return ua > ub }
            if a.list.count != b.list.count { return a.list.count > b.list.count }
            return a.workspace.localizedStandardCompare(b.workspace) == .orderedAscending
        }
    }

    /// 页签上的顺序：先按进度（见 order），同一档里分高的在前
    static func sort(_ items: [WorkItem]) -> [WorkItem] {
        items.enumerated().sorted { a, b in
            let ia = order.firstIndex(of: a.element.verdict) ?? 9, ib = order.firstIndex(of: b.element.verdict) ?? 9
            if ia != ib { return ia < ib }
            let sa = a.element.score ?? -1, sb = b.element.score ?? -1
            return sa != sb ? sa > sb : a.offset < b.offset
        }.map(\.element)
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
    var fakeJudge: (([[String: Any]]) async -> [String: WorkItemJudgement])?
    /// 测试用：替代真的一键执行脚本（参数：编号 → 脚本交回的 JSON）
    var fakeLaunch: ((String) async -> [String: Any])?

    private var querying = false

    init() { load() }

    /// 全部（含归档的）
    var items: [WorkItem] { result?.items ?? [] }
    /// 弹窗里显示、页签数字算的：没归档的
    var visible: [WorkItem] { items.filter { !$0.archived() } }
    var archived: [WorkItem] { items.filter { $0.archived() } }
    func count(_ verdict: String) -> Int { items.filter { $0.verdict == verdict }.count }
    var threshold: Int { WorkItemJudge.threshold }
    func item(_ code: String) -> WorkItem? { items.first { $0.code.caseInsensitiveCompare(code) == .orderedSame } }

    // MARK: 存取
    private func load() {
        guard let d = FileManager.default.contents(atPath: WorkItemFiles.result) else { return }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        result = try? dec.decode(WorkItemsResult.self, from: d)
        // 旧版结果里没存更新时间：从同步时查到的事实里补上，不用等下次同步就能判断归档
        if let r = result, r.items.contains(where: { $0.updatedAt == nil }),
           let fd = FileManager.default.contents(atPath: WorkItemFiles.facts),
           let j = try? JSONSerialization.jsonObject(with: fd) as? [String: Any], let fs = j["items"] as? [[String: Any]] {
            let up = Dictionary(fs.compactMap { f -> (String, String)? in
                guard let c = f["code"] as? String, let u = f["updatedAt"] as? String, !u.isEmpty else { return nil }; return (c, u)
            }, uniquingKeysWith: { a, _ in a })
            for i in result!.items.indices where result!.items[i].updatedAt == nil { result!.items[i].updatedAt = up[result!.items[i].code] }
        }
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
        // 2) 工作项 bot 判断：上次判断过、事实也没变的沿用；其余的一起交给 AI（尽量少开会话）
        let t0 = Date()
        let prev = Dictionary((result?.items ?? []).map { ($0.code, $0) }, uniquingKeysWith: { a, _ in a })
        var reusedItems: [String: WorkItem] = [:]
        var toJudge: [[String: Any]] = []
        for f in facts {
            let c = (f["code"] as? String) ?? ""
            // 以前判断成已完成、但还没说代码上没上的，再判断一次（归档要看这一项）
            if let o = prev[c], let fp = o.fp, fp == WorkItemJudge.fingerprint(f), !(o.verdict == "已完成" && o.landed == nil) { reusedItems[c] = WorkItemJudge.reuse(o, f) } else { toJudge.append(f) }
        }
        var verdicts: [String: WorkItemJudgement] = [:]
        var judgeError: String? = nil
        var used = result?.backend ?? ""
        var sessions = 0
        if !toJudge.isEmpty {
            if let fake = fakeJudge {
                phase = "工作项 bot 在判断进度、打信心分（\(toJudge.count) 条）…"
                verdicts = await fake(toJudge); used = "测试"
                sessions = (toJudge.count + WorkItemJudge.batchSize - 1) / WorkItemJudge.batchSize
            } else {
                let r = await judge(toJudge)
                verdicts = r.verdicts; judgeError = r.error; used = r.backend; sessions = r.sessions
            }
        }
        let missing = judgeError.map { "工作项 bot 没判断成：" + $0 } ?? "工作项 bot 这条没给结论"
        let items = facts.map { f -> WorkItem in
            let c = (f["code"] as? String) ?? ""
            var it = reusedItems[c] ?? WorkItemJudge.merge(f, verdicts[c], missing: missing)
            it.launch = prev[c]?.launch   // 一键执行的情况跟着这条走
            return it
        }
        result = WorkItemsResult(syncedAt: Date(), items: WorkItemJudge.sort(items), total: (j["total"] as? Int) ?? items.count,
                                 excluded: (j["excluded"] as? [String: Int]) ?? [:], notes: (j["notes"] as? [String]) ?? [], backend: used,
                                 judgedNow: toJudge.count, reused: reusedItems.count, sessions: sessions, seconds: Int(Date().timeIntervalSince(t0)))
        save()
        let missed = toJudge.filter { verdicts[($0["code"] as? String) ?? ""] == nil }.count
        error = judgeError.map { "Linky 已同步，但工作项 bot 没判断成：" + $0 }
            ?? (missed > 0 ? "工作项 bot 有 \(missed) 条没给结论，这几条标成了「判断不了」，下次同步会再判断" : nil)
    }

    // MARK: 交给工作项 bot（走「助手」现在用的底层）
    private func judge(_ facts: [[String: Any]]) async -> (verdicts: [String: WorkItemJudgement], error: String?, backend: String, sessions: Int) {
        let pick = FeatureAI.issue.backend()
        guard let b = pick else { return ([:], "没有能用的 AI 底层（Kiro / 灵基）：到「设置 → 外部工具」装好并打开", "", 0) }
        let spec = AssistFiles.load("issue")
        let sys = WorkItemJudge.system(spec)
        let batches = stride(from: 0, to: facts.count, by: WorkItemJudge.batchSize).map { Array(facts[$0..<min($0 + WorkItemJudge.batchSize, facts.count)]) }
        let selectedModel = b.runtime.flatMap { FeatureAI.issue.model($0) }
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
            return ([:], (error as? ACPError)?.message ?? error.localizedDescription, b.label, 0)
        }
        defer { conn.stop() }
        var all: [String: WorkItemJudgement] = [:]
        var errs: [String] = []
        var finished = 0
        var opened = 0
        let who = spec?.name ?? "工作项 bot"
        phase = "\(who) 在判断进度、打信心分（\(facts.count) 条，0/\(batches.count) 批，用 \(b.label)）"
        func one(_ batch: [[String: Any]]) async -> ([String: WorkItemJudgement], String?) {
            var lastErr: String? = nil
            for _ in 0..<2 {   // 一批没认出结果就换个新会话再试一次
                do {
                    let sid = try await conn.newSession(cwd: AssistFiles.work, system: sys)
                    opened += 1
                    defer { conn.close(sid) }
                    try await conn.setModel(sid, selectedModel)
                    texts.v[sid] = ""
                    let p = (conn.systemPromptInSession ? "" : sys + "\n\n") + WorkItemJudge.task(batch)
                    _ = try await conn.prompt(sid, p, timeout: WorkItemJudge.timeout)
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
        await withTaskGroup(of: ([String: WorkItemJudgement], String?).self) { g in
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
                phase = "\(who) 在判断进度、打信心分（\(facts.count) 条，\(finished)/\(batches.count) 批，用 \(b.label)）"
                add()
            }
        }
        let err: String? = all.isEmpty ? (errs.first ?? "没有交回结果") : nil
        return (all, err, b.label, opened)
    }

    // MARK: 一键执行（唯一写 Linky 的操作）：建 Build 任务并让本机 Build 执行
    /// 分数没达到阈值、已完成、正在发起或已经发起成功的，不做
    func launch(_ code: String) {
        guard let i = result?.items.firstIndex(where: { $0.code == code }), let it = result?.items[i] else { return }
        guard it.ready(threshold), ["", "user_story", "bug"].contains(it.type), it.launch?.state != "发起中", it.launch?.state != "已发起" else { return }
        result?.items[i].launch = WorkItemLaunch(at: Date(), state: "发起中")
        save()
        Task {
            let o = await self.script(["launch", "--code", code, "--out", WorkItemFiles.dir] + (it.workspaceId.map { ["--ws", $0] } ?? []), fake: self.fakeLaunch.map { f in { await f(code) } })
            guard let k = self.result?.items.firstIndex(where: { $0.code == code }) else { return }
            var l = WorkItemLaunch(at: Date(), state: "已发起", checkedAt: Date())
            if let e = o["error"] as? String { l.state = "失败"; l.error = e }
            else { l.task = (o["task"] as? String) ?? ""; l.progress = (o["progress"] as? String) ?? "" }
            self.result?.items[k].launch = l
            self.save()
        }
    }

    /// 已发起的：重新查一下 Build 任务到哪了（只读）
    func refreshLaunch(_ code: String) {
        guard let i = result?.items.firstIndex(where: { $0.code == code }), let l = result?.items[i].launch, l.state == "已发起", !l.task.isEmpty else { return }
        result?.items[i].launch?.progress = "正在查…"
        Task {
            let o = await self.script(["progress", "--task", l.task, "--code", code], fake: self.fakeLaunch.map { f in { await f("progress:" + code) } })
            guard let k = self.result?.items.firstIndex(where: { $0.code == code }) else { return }
            self.result?.items[k].launch?.progress = (o["progress"] as? String) ?? ("没查到进度：" + ((o["error"] as? String) ?? "原因不明"))
            self.result?.items[k].launch?.checkedAt = Date()
            self.save()
        }
    }

    /// 跑 workitems.py 的 launch / progress，取最后一行 JSON
    private func script(_ args: [String], fake: (() async -> [String: Any])?) async -> [String: Any] {
        if let fake { return await fake() }
        guard FileManager.default.fileExists(atPath: WorkItemFiles.script) else { return ["error": "缺少脚本，重新跑一次 install.sh"] }
        let o = await ActionProc.run("/usr/bin/python3", [WorkItemFiles.script] + args, cwd: WorkItemFiles.dir, env: ActionProc.env(), timeout: 300)
        if o.timedOut { return ["error": "超过 5 分钟没回应，已停止；到 Linky 里看一下任务建了没有"] }
        let last = String(decoding: o.out, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        if let j = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any] { return j }
        let err = String(String(decoding: o.err, as: UTF8.self).suffix(200)).trimmingCharacters(in: .whitespacesAndNewlines)
        return ["error": err.isEmpty ? "脚本没有交回结果" : err]
    }

    /// 截图用：页签打开时展开哪条、选哪个筛选标签
    var demoOpen: String?
    var demoFilter: WorkItemFilter?
    var demoWorkspace: String?
    var demoQuery: String?

    /// 截图用：直接放一份结果
    func setDemo(_ r: WorkItemsResult?, syncing s: Bool = false, phase p: String = "", error e: String? = nil) {
        result = r; syncing = s; phase = p; error = e; startedAt = s ? Date().addingTimeInterval(-42) : nil
    }

    /// 测试用：忘掉一条的判断（下次同步会再交给 AI）
    func debugForget(_ i: Int) { result?.items[i].fp = nil }

    /// 测试用：等同步做完
    func waitIdle(_ timeout: TimeInterval) async -> Bool { await Hub.wait(timeout) { !self.syncing } }

    /// notchctl issue list 的一条
    static func json(_ i: WorkItem) -> [String: Any] {
        var o: [String: Any] = ["code": i.code, "title": i.title, "typeName": i.typeName, "status": i.status, "workspace": i.workspace,
                                "mine": i.mine, "created": i.created, "verdict": i.verdict, "reason": i.reason, "url": i.url]
        if let sc = i.score { o["score"] = sc; o["ready"] = i.ready(WorkItemJudge.threshold) }
        if let s = i.summary { o["summary"] = s }
        if let n = i.needs { o["needs"] = n }
        if i.archived() { o["archived"] = true }
        if let u = i.updatedAt { o["updatedAt"] = u }
        if let l = i.launch { o["launch"] = ["state": l.state, "task": l.task, "progress": l.progress, "error": l.error].filter { !$0.value.isEmpty } }
        return o
    }

    /// issue show 多给的：五项得分和依据
    static func detailJSON(_ i: WorkItem) -> [String: Any] {
        var o = json(i)
        if let d = i.dims { o["dims"] = Dictionary(uniqueKeysWithValues: zip(WorkItemJudge.dims, d).map { ($0.0.name, "\($0.1)/\($0.0.max)") }) }
        if let b = i.basis { o["basis"] = b }
        return o
    }

    func statusJSON() -> [String: Any] {
        var o: [String: Any] = ["syncing": syncing, "count": visible.count, "archived": archived.count, "threshold": threshold]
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
            if flag(a, "ready") { l = l.filter { $0.ready(s.threshold) } }
            if flag(a, "needs") { l = l.filter { $0.lacking(s.threshold) } }
            if !flag(a, "archived") { l = l.filter { !$0.archived() } }   // 归档的默认不列，--archived 一起列
            o["items"] = l.map(WorkItemStore.json)
            return o
        case "show":
            let c = try need(a, "code", "工作项编号，如 US-2026-000101")
            guard let it = s.item(c) else { throw HubError(message: "上次同步的结果里没有 \(c)：先 issue list 看编号，或 issue sync 重新同步") }
            var o = WorkItemStore.detailJSON(it)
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
