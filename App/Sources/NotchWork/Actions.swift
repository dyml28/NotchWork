import AppKit
import ServiceManagement

enum Actions {
    /// 回到对话：Kiro 按对话编号打开那个会话；灵基打开对应通道的客户端
    static func goBack(_ c: Conv) {
        if c.tool.lowercased().hasPrefix("kiro") {
            if let slot = kiroSlot(for: c.session),
               let url = URL(string: "kirocrew://chat?sid=" + (slot.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "._:-"))) ?? slot)) {
                NSWorkspace.shared.open(url); return
            }
            NSWorkspace.shared.open(URL(string: "kirocrew://")!); return
        }
        let app: String
        if c.tool.contains("Beta") { app = "/Applications/金蝶灵基Beta.app" }
        else if c.tool.lowercased().contains("devops") { app = "/Applications/金蝶灵基Devops.app" }
        else { app = "/Applications/金蝶灵基.app" }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init())
    }

    /// Kiro Crew 的会话表：键是界面里的会话位置，值里的 sid 是 AI 拿到的对话编号
    static func kiroSlot(for session: String) -> String? {
        let p = (NSHomeDirectory() as NSString).appendingPathComponent(".kiro/crew/session_map.json")
        guard let d = FileManager.default.contents(atPath: p),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        for (k, v) in obj {
            if let m = v as? [String: Any], (m["sid"] as? String) == session { return k }
        }
        return nil
    }

    // MARK: 规则
    struct RuleTarget: Decodable, Identifiable { var name: String; var path: String; var installed: Bool; var parentExists: Bool; var id: String { name } }

    @discardableResult
    static func runCLI(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [Paths.cli] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        do { try p.run() } catch { return "运行失败：\(error.localizedDescription)" }
        p.waitUntilExit()
        return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    static func ruleStatus() -> [RuleTarget] {
        let s = runCLI(["rules-status"])
        return (try? JSONDecoder().decode([RuleTarget].self, from: Data(s.utf8))) ?? []
    }

    static func installRule(_ name: String) -> String { runCLI(["install-rules", "--target", name]) }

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
