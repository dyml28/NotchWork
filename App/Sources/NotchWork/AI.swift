import Foundation

/// AI 能力的公共部分：每个 AI 的工作目录、清理输出。
/// 用哪个 AI、怎么调，见 Runtimes.swift（AIRuntime / AIPrefs / AIRunner）。

struct AIError: Error { let msg: String }

enum AI {
    static let root = (Paths.home as NSString).appendingPathComponent("ai")

    /// 设置页「试一下」：只读地问一句，看能不能用
    @MainActor
    static func tryOut(_ rt: AIRuntime, timeout: TimeInterval = 120) async -> Result<String, AIError> {
        let d = dir(rt.rawValue)
        let o = await AIRunner.run(rt, "只回复 OK 两个字母，不要做别的", tools: ["fs_read"], cwd: d, timeout: timeout)
        ToolsStore.shared.record(rt, o)
        if o.timedOut { return .failure(AIError(msg: "超过 \(Int(timeout)) 秒没跑完，已停止")) }
        if let p = o.problem { return .failure(AIError(msg: p)) }
        return .success(o.text)
    }

    /// 去掉颜色控制符和命令行自己的提示行
    static func clean(_ s: String) -> String {
        let noAnsi = s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        return noAnsi.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("[sandbox]") && !$0.hasPrefix("ZCode Built-in") }
            .joined(separator: "\n")
    }

    static func dir(_ n: String) -> String {
        let d = (root as NSString).appendingPathComponent(n)
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }
}
