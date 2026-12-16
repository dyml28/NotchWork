import Foundation

// MARK: - 「助手」里谁用哪个 AI、哪个模型
// 运行时 = 用哪个 AI 工具 + 用哪个模型。总管在弹窗助手页签顶上的小胶囊里选（记住上次的，每个 AI 各记一个模型）；
// 每个 bot 在客户端「助手」页自己的详情里选，默认「跟随总管」。bot 被别的 bot 叫来时也用它自己的配置。
// 模型列表不写死：都从工具自己的 ACP 会话里取（见 ACP.swift 开头），取到就记下来；取不到也能手填。「默认」= 不切，用工具自己的默认模型。
// bot 选的 AI 关掉了、没装或检测出不可用：这次退回总管用的，在它的回复卡片上说一句。
// bot 的选择存在 <数据目录>/assistant/runtimes.json（按 bot 的内部编号），和 bot 定义分开：恢复默认、重装都不影响它。

/// 一个可选的模型
struct ModelOpt: Codable, Hashable, Sendable {
    var id: String
    var name: String
}

/// 工具在 session/new 里给的模型信息
struct ACPModels: Equatable, Sendable {
    enum Via: Equatable, Sendable { case setModel, config(String) }
    var via: Via
    var options: [ModelOpt]
    /// 现在用的
    var current: String
    /// 会话开的时候用的 = 工具自己的默认
    var defaultId: String

    /// 两种写法都认：models {currentModelId, availableModels}（Kiro）、configOptions 里 category = model 的那项（灵基）
    static func parse(_ r: [String: Any]) -> ACPModels? {
        if let cs = r["configOptions"] as? [[String: Any]],
           let c = cs.first(where: { ($0["category"] as? String) == "model" || ($0["id"] as? String) == "model" }),
           let cid = c["id"] as? String {
            let opts = ((c["options"] as? [[String: Any]]) ?? []).compactMap { o -> ModelOpt? in
                guard let v = o["value"] as? String, !v.isEmpty else { return nil }
                return ModelOpt(id: v, name: (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? v)
            }
            let cur = (c["currentValue"] as? String) ?? opts.first?.id ?? ""
            if !opts.isEmpty || !cur.isEmpty { return ACPModels(via: .config(cid), options: opts, current: cur, defaultId: cur) }
        }
        if let m = r["models"] as? [String: Any] {
            let opts = ((m["availableModels"] as? [[String: Any]]) ?? []).compactMap { o -> ModelOpt? in
                guard let v = o["modelId"] as? String, !v.isEmpty else { return nil }
                return ModelOpt(id: v, name: (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? v)
            }
            let cur = (m["currentModelId"] as? String) ?? ""
            if !opts.isEmpty || !cur.isEmpty { return ACPModels(via: .setModel, options: opts, current: cur, defaultId: cur) }
        }
        return nil
    }
}

/// 各 AI 的模型列表（从工具取来的，记在本机设置里，下次打开先用旧的）
@MainActor
final class ModelCatalog: ObservableObject {
    static let shared = ModelCatalog()
    struct Entry: Codable, Equatable { var options: [ModelOpt]; var defaultId: String; var at: Date }
    static let key = "assistModels"
    /// 多久以后重新问一次工具
    static let stale: TimeInterval = 6 * 3600

    @Published var lists: [String: Entry] = [:]
    @Published private(set) var loading: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.key), let m = try? JSONDecoder().decode([String: Entry].self, from: d) { lists = m }
    }

    static func store(_ b: AssistBackend, _ ms: ACPModels) { shared.put(b, ms) }

    func put(_ b: AssistBackend, _ ms: ACPModels) {
        guard !ms.options.isEmpty else { return }
        lists[b.rawValue] = Entry(options: ms.options, defaultId: ms.defaultId, at: Date())
        errors[b.rawValue] = nil
        if let d = try? JSONEncoder().encode(lists) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    func entry(_ b: AssistBackend) -> Entry? { lists[b.rawValue] }
    func options(_ b: AssistBackend) -> [ModelOpt] { lists[b.rawValue]?.options ?? [] }
    func isLoading(_ b: AssistBackend) -> Bool { loading.contains(b.rawValue) }
    func error(_ b: AssistBackend) -> String? { errors[b.rawValue] }

    /// 界面上的名字：nil = 「默认」；列表里有就用工具给的名字（灵基的 expert 显示成「专家」）
    func name(_ b: AssistBackend, _ model: String?) -> String {
        guard let m = model, !m.isEmpty else { return "默认" }
        return options(b).first { $0.id == m }?.name ?? m
    }
    /// 「默认」后面括号里写工具现在的默认是哪个
    func defaultLabel(_ b: AssistBackend) -> String {
        if b == .build { return "默认（Build 的专家档位）" }
        guard let d = entry(b)?.defaultId, !d.isEmpty else { return "默认" }
        return "默认（\(name(b, d))）"
    }

    /// 没有列表或太旧了：在后台开一个会话问工具要（问完马上关掉）
    func ensure(_ b: AssistBackend, force: Bool = false) {
        if !force, let e = entry(b), Date().timeIntervalSince(e.at) < Self.stale { return }
        guard !loading.contains(b.rawValue), b.installed else { return }
        loading.insert(b.rawValue)
        Task {
            let why = await Self.probe(b)
            self.loading.remove(b.rawValue)
            if let why, self.entry(b) == nil { self.errors[b.rawValue] = why }
        }
    }

    /// 开一个临时连接拿模型列表；成功返回 nil（列表在 newSession 里记下了），失败返回原因
    static func probe(_ b: AssistBackend) async -> String? {
        if b == .build {
            switch await BuildRuntime.options(force: true) {
            case .success(let o):
                if !o.models.isEmpty { shared.putBuild(o.models) }
                return o.models.isEmpty ? "灵基 Build 没给出模型列表" : nil
            case .failure(let f): return f.message
            }
        }
        let c = ACPConn(b)
        do {
            try FileManager.default.createDirectory(atPath: AssistFiles.work, withIntermediateDirectories: true)
            try c.start(cwd: AssistFiles.work)
            defer { c.stop() }
            try await c.initialize()
            let sid = try await c.newSession(cwd: AssistFiles.work, system: nil)
            let got = c.models(sid)
            c.close(sid)
            // newSession 里是异步记的，这里直接再记一次，调用方马上就能读到
            if let got { shared.put(b, got) }
            return got == nil || got?.options.isEmpty == true ? "\(b.label) 没给出模型列表" : nil
        } catch {
            return (error as? ACPError)?.message ?? error.localizedDescription
        }
    }
}

/// 一个 bot 选的 AI 和模型；ai 为 nil = 跟随总管（这时模型也跟随总管）；model 为 nil = 这个 AI 自己的默认
struct BotRuntime: Codable, Equatable, Sendable {
    var ai: String? = nil
    var model: String? = nil
    var follows: Bool { ai == nil }
}

enum AssistRuntimes {
    static var path: String { (AssistFiles.dir as NSString).appendingPathComponent("runtimes.json") }
    private struct File: Codable { var bots: [String: BotRuntime] = [:] }

    private static func read() -> File {
        guard let d = FileManager.default.contents(atPath: path), let f = try? JSONDecoder().decode(File.self, from: d) else { return File() }
        return f
    }
    private static func write(_ f: File) {
        try? FileManager.default.createDirectory(atPath: AssistFiles.dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(f) { try? d.write(to: URL(fileURLWithPath: path), options: .atomic) }
    }

    static func get(_ key: String) -> BotRuntime { read().bots[key] ?? BotRuntime() }

    /// 存一个 bot 的选择：跟随总管时不留记录；跟随总管就不存模型
    static func set(_ key: String, _ r: BotRuntime) {
        var f = read()
        var v = r
        if v.ai == nil { v.model = nil }
        if let m = v.model?.trimmingCharacters(in: .whitespacesAndNewlines) { v.model = m.isEmpty ? nil : m }
        if v == BotRuntime() { f.bots[key] = nil } else { f.bots[key] = v }
        write(f)
    }

    static func remove(_ key: String) { var f = read(); if f.bots[key] != nil { f.bots[key] = nil; write(f) } }

    /// 这一次实际用哪个
    struct Pick: Equatable {
        var backend: AssistBackend
        var model: String?
        /// 用的是 bot 自己选的（不是跟随总管、也不是退回来的）
        var own: Bool
        /// 退回总管时写在卡片上的一句话
        var note: String?
    }

    /// 选的 AI 为什么现在用不了；nil = 能用
    static func unusableWhy(_ raw: String) -> String? {
        guard let b = AssistBackend(rawValue: raw) else { return "桌宠已经不支持它了" }
        if b == .build {
            if ToolSwitch.stored(BuildRuntime.toolId) == false { return "在设置里关掉了" }
            if BuildRuntime.exe == nil { return "本机没装 linky 命令行" }
            if BuildRuntime.unusable { return BuildRuntime.health.map { $0.reason.isEmpty ? "检测出用不了" : $0.reason } ?? "检测出用不了" }
            return nil
        }
        guard let rt = b.runtime else { return "桌宠已经不支持它了" }
        if ToolSwitch.stored(rt.toolId) == false { return "在设置里关掉了" }
        if rt.resolveRaw() == nil { return "本机没装" }
        if HealthCache.unusable(rt) { return HealthCache.get(rt).map { $0.reason.isEmpty ? "检测出用不了" : $0.reason } ?? "检测出用不了" }
        if !b.installed { return "在设置里关掉了" }
        return nil
    }

    static func label(_ raw: String) -> String { AssistBackend(rawValue: raw)?.label ?? raw }

    static func resolve(_ key: String, boss: AssistBackend, bossModel: String?, modelName: (AssistBackend, String?) -> String) -> Pick {
        resolve(get(key), boss: boss, bossModel: bossModel, modelName: modelName)
    }

    static func resolve(_ r: BotRuntime, boss: AssistBackend, bossModel: String?, modelName: (AssistBackend, String?) -> String) -> Pick {
        guard let ai = r.ai else { return Pick(backend: boss, model: bossModel, own: false) }
        if unusableWhy(ai) == nil, let b = AssistBackend(rawValue: ai) { return Pick(backend: b, model: r.model, own: true) }
        return Pick(backend: boss, model: bossModel, own: false, note: fallbackNote(label(ai), why: unusableWhy(ai) ?? "用不了", boss: boss, bossModel: bossModel, modelName: modelName))
    }

    static func fallbackNote(_ chosen: String, why: String, boss: AssistBackend, bossModel: String?, modelName: (AssistBackend, String?) -> String) -> String {
        "选的 \(chosen) 现在用不了（\(why)），这次用了\(bossName)的 \(boss.label) · \(modelName(boss, bossModel))"
    }
}
