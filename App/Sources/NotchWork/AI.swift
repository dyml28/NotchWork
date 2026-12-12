import Foundation

/// AI 能力：调本机的 AI 命令行（Kiro、ZCode），给一段提示词，拿回一段文字。
/// 只是底层能力，界面上用在哪里以后再定。
/// 每个工具有自己的工作目录；resume 为真时，接上这个目录里最近的一次对话。
enum AITool: String, CaseIterable, Identifiable {
    case kiro = "Kiro", zcode = "ZCode"
    var id: String { rawValue }
}

struct AIError: Error { let msg: String }

enum AI {
    static let root = (Paths.home as NSString).appendingPathComponent("ai")
    private static let home = NSHomeDirectory()

    /// 本机找不到就返回没装的原因
    static func check(_ t: AITool) -> String? {
        switch command(t, "", resume: false) { case .success: nil; case .failure(let e): e.msg }
    }

    /// 跑一次。默认只读：Kiro 只给读文件、搜索、查网页这些不改东西的工具；ZCode 用只看不改的模式。
    static func run(_ t: AITool, _ prompt: String, resume: Bool = false, timeout: TimeInterval = 300) async -> Result<String, AIError> {
        let cmd: (exe: String, args: [String], dir: String)
        switch command(t, prompt, resume: resume) {
        case .success(let c): cmd = c
        case .failure(let e): return .failure(e)
        }
        return await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cmd.exe)
            p.arguments = cmd.args
            p.currentDirectoryURL = URL(fileURLWithPath: cmd.dir)
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
            env["NO_COLOR"] = "1"
            p.environment = env
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            // 输出可能很长，边跑边读，免得管道塞满把命令卡住
            let lock = NSLock()
            var o = Data(), e = Data()
            out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); o.append(d); lock.unlock() }
            err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; lock.lock(); e.append(d); lock.unlock() }
            var timedOut = false
            let killer = DispatchWorkItem { timedOut = true; p.terminate() }
            p.terminationHandler = { pr in
                killer.cancel()
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                o.append(out.fileHandleForReading.readDataToEndOfFile())
                e.append(err.fileHandleForReading.readDataToEndOfFile())
                let text = clean(String(decoding: o, as: UTF8.self)).trimmingCharacters(in: .whitespacesAndNewlines)
                if timedOut { cont.resume(returning: .failure(AIError(msg: "超过 \(Int(timeout)) 秒没跑完，已停止"))); return }
                if pr.terminationStatus != 0 && text.isEmpty {
                    let tail = clean(String(decoding: e, as: UTF8.self)).split(separator: "\n").suffix(4).joined(separator: "\n")
                    cont.resume(returning: .failure(AIError(msg: "没跑成功" + (tail.isEmpty ? "" : "：" + tail))))
                } else {
                    cont.resume(returning: .success(text))
                }
            }
            do {
                try p.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            } catch {
                cont.resume(returning: .failure(AIError(msg: "启动失败：\(error.localizedDescription)")))
            }
        }
    }

    /// 去掉颜色控制符和命令行自己的提示行
    static func clean(_ s: String) -> String {
        let noAnsi = s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        return noAnsi.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("[sandbox]") && !$0.hasPrefix("ZCode Built-in") }
            .joined(separator: "\n")
    }

    private static func command(_ t: AITool, _ q: String, resume: Bool) -> Result<(exe: String, args: [String], dir: String), AIError> {
        switch t {
        case .kiro:
            guard let exe = find(["\(home)/.local/bin/kiro-cli", "/opt/homebrew/bin/kiro-cli", "/usr/local/bin/kiro-cli"]) else {
                return .failure(AIError(msg: "本机没找到 kiro-cli"))
            }
            var a = ["chat", "--no-interactive", "--trust-tools=fs_read,grep,glob,web_search,web_fetch"]
            if resume { a.append("--resume") }
            a.append(q)
            return .success((exe, a, dir("kiro")))
        case .zcode:
            guard let node = find(["\(home)/.local/bin/node", "/opt/homebrew/bin/node", "/usr/local/bin/node",
                                   "\(home)/.zcode/cli/node-fallback/v1/node"]) else {
                return .failure(AIError(msg: "本机没找到 node，ZCode 的命令行要用它"))
            }
            guard let entry = prepareZCode() else { return .failure(AIError(msg: "没找到 ZCode.app，或它里面没有命令行")) }
            var a = [entry]
            if resume { a.append("-c") }
            a += ["-p", q, "--mode", "plan"]
            return .success((node, a, dir("zcode")))
        }
    }

    private static func find(_ l: [String]) -> String? { l.first { FileManager.default.isExecutableFile(atPath: $0) } }
    private static func dir(_ n: String) -> String {
        let d = (root as NSString).appendingPathComponent(n)
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    /// ZCode 的命令行要从「往上 5 层有 config 文件夹」的位置启动才找得到配置，
    /// 所以复制一份到固定目录，旁边链上 App 里的配置。ZCode 升级后自动重新复制。
    private static func prepareZCode() -> String? {
        let res = "/Applications/ZCode.app/Contents/Resources"
        let src = res + "/glm/zcode.cjs"
        let fm = FileManager.default
        guard fm.fileExists(atPath: src) else { return nil }
        let rt = (root as NSString).appendingPathComponent("zcode-runtime")
        let dstDir = rt + "/a/b/c/d/x", dst = dstDir + "/zcode.cjs", cfg = rt + "/config"
        try? fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
        if (try? fm.destinationOfSymbolicLink(atPath: cfg)) != res + "/config" {
            try? fm.removeItem(atPath: cfg)
            try? fm.createSymbolicLink(atPath: cfg, withDestinationPath: res + "/config")
        }
        let a = try? fm.attributesOfItem(atPath: src), b = try? fm.attributesOfItem(atPath: dst)
        let same = (a?[.size] as? Int) == (b?[.size] as? Int)
            && (b?[.modificationDate] as? Date).map { $0 >= ((a?[.modificationDate] as? Date) ?? .distantFuture) } == true
        if !same {
            try? fm.removeItem(atPath: dst)
            guard (try? fm.copyItem(atPath: src, toPath: dst)) != nil else { return nil }
        }
        return dst
    }
}
