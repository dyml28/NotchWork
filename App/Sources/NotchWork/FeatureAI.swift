import Foundation

enum FeatureAI: String, CaseIterable {
    case background, action, generate, discover, digest, topics, attachment, image, screenText, issue, code

    var label: String {
        switch self {
        case .background: "后台默认"
        case .action: "一键动作"
        case .generate: "生成动作"
        case .discover: "找可固化流程"
        case .digest: "事项小结"
        case .topics: "主题卡片"
        case .attachment: "云之家附件归属"
        case .image: "云之家图片转述"
        case .screenText: "桌宠提取文字"
        case .issue: "工作项判断"
        case .code: "代码功能归类"
        }
    }

    var acp: Bool { self == .issue || self == .code }
    var runtimeKey: String { "featureAI.\(rawValue)" }
    func modelKey(_ rt: AIRuntime) -> String { "\(runtimeKey).model.\(rt.rawValue)" }

    var preferred: AIRuntime? {
        AIRuntime(rawValue: UserDefaults.standard.string(forKey: runtimeKey) ?? "")
    }

    func current() -> AIRuntime? {
        if ProcessInfo.processInfo.environment["NOTCH_AI"] == nil, let rt = preferred, rt.installed { return rt }
        return AIPrefs.current()
    }

    @MainActor func backend() -> AssistBackend? {
        let available = AssistBackend.acpAvailable
        if let rt = preferred, let b = available.first(where: { $0.runtime == rt }) { return b }
        let boss = AssistantStore.shared.backend
        return available.contains(boss) ? boss : available.first
    }

    func model(_ rt: AIRuntime) -> String? {
        guard rt != .zcode else { return nil }
        if let id = UserDefaults.standard.string(forKey: modelKey(rt)) {
            return id.isEmpty ? nil : id
        }
        return self == .background || acp ? nil : FeatureAI.background.model(rt)
    }
}
