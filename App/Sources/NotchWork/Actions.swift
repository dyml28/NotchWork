import AppKit
import ServiceManagement

enum Actions {
    /// 在客户端打开原会话。
    @MainActor static var openConversation: ((String) -> Void)?
    @MainActor static func goBack(_ c: Conv) {
        if let ch = LingeeChannel(tool: c.tool), let db = LingeeFind.dbPath(ch) {
            Task {
                let id = await Task.detached {
                    if case .found(let match) = LingeeMatch.resolve(session: c.session, dbPath: db) { return match.session }
                    return c.session
                }.value
                openConversation?(ch.label + "::" + id)
            }
            return
        }
        if c.tool.lowercased().hasPrefix("kiro") || c.tool == "Orca" {
            openConversation?(c.tool == "Orca" && !c.session.hasPrefix("sess_") ? "Orca::" + c.session : c.session); return
        }
        let app: String
        if c.tool.contains("Beta") { app = "/Applications/金蝶灵基Beta.app" }
        else if c.tool.lowercased().contains("devops") { app = "/Applications/金蝶灵基Devops.app" }
        else { app = "/Applications/金蝶灵基.app" }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init())
    }

    // MARK: 开机启动
    static var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    static func setLaunchAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            return nil
        } catch { return error.localizedDescription }
    }

    static func revealData() { NSWorkspace.shared.selectFile(Paths.data, inFileViewerRootedAtPath: "") }
}
