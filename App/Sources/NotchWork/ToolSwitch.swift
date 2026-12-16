import Foundation

// MARK: - 外部工具的启用开关
// 设置 → 外部工具里每个工具一个开关。关掉的桌宠完全不用：默认 AI、助手页签的切换、后台问答、能不能用的检测、
// Orca 的 AI 待办和回复 Orca 对话、Kiro 对话的后台回复，全都当它不在。
// 默认：本机装好、而且没检测出不能用的算开；没装的一律算关（开关灰掉，不能打开）。
// 主人动过开关才记下来（键是外部工具的 id），没动过的跟着「装没装、能不能用」走，所以以后装上的工具自动算开。

enum ToolSwitch {
    static let key = "toolEnabled"
    private static let lock = NSLock()
    /// 测试用：不读不写本机设置
    static var memory: [String: Bool]? = nil

    private static var saved: [String: Bool] {
        if let m = memory { return m }
        return (UserDefaults.standard.dictionary(forKey: key) as? [String: Bool]) ?? [:]
    }

    /// 主人动过开关的话是什么；没动过返回 nil
    static func stored(_ id: String) -> Bool? { lock.lock(); defer { lock.unlock() }; return saved[id] }

    /// 本机装没装（不看开关）
    static func detected(_ id: String) -> Bool {
        if id == "orca" { return OrcaApp.detected }
        if id == "yzj-cli" { return ToolFinder.find("yzj-cli") != nil }
        if id == BuildRuntime.toolId { return BuildRuntime.exe != nil }
        return AIRuntime.all(toolId: id)?.resolveRaw() != nil
    }

    /// 不看装没装：开关允不允许用（没动过时，检测出不能用的算关）
    static func allowed(_ id: String) -> Bool {
        if let s = stored(id) { return s }
        if let rt = AIRuntime.all(toolId: id) { return !HealthCache.unusable(rt) }
        return true
    }

    /// 开着：装好了、开关允许
    static func isOn(_ id: String) -> Bool { detected(id) && allowed(id) }

    static func set(_ id: String, _ on: Bool) {
        lock.lock()
        var m = saved
        m[id] = on
        if memory != nil { memory = m } else { UserDefaults.standard.set(m, forKey: key) }
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        if memory != nil { memory = [:] } else { UserDefaults.standard.removeObject(forKey: key) }
        lock.unlock()
    }

    /// 一个都没开、但本机装着的：给提示用
    static var allOffButInstalled: Bool {
        let ids = AIRuntime.allCases.map(\.toolId)
        return !ids.contains { isOn($0) } && ids.contains { detected($0) }
    }

    /// 关掉的工具用不了时的说法
    static func offMsg(_ label: String) -> String { "\(label) 在设置里关掉了：到「设置 → 外部工具」打开它的开关" }
}

extension AIRuntime {
    /// 对应的外部工具 id（设置页那一行）
    var toolId: String {
        switch self {
        case .kiro: "kiro-cli"
        case .lingee: "lingee-cli"
        default: rawValue
        }
    }
    static func all(toolId id: String) -> AIRuntime? { allCases.first { $0.toolId == id } }

    /// 本机装了但在设置里关掉了
    var switchedOff: Bool { resolveRaw() != nil && !ToolSwitch.allowed(toolId) }

    /// 用不了时给主人的一句话：关掉的说去打开，没装的说去装
    var missingMsg: String { switchedOff ? ToolSwitch.offMsg(label) : "本机没找到 \(cli)，可以到「设置 → 外部工具」安装" }
}
