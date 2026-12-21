import Foundation
import SwiftUI

// MARK: - 外部工具：列出、检测、一键安装/更新
// 只列这六种：灵基、Kiro、Orca、Claude Code、Codex、ZCode（主人 2026-12 定的，别的要用时再加）。
// 能用官方一行命令装的给按钮（npm 包、官方安装脚本）；装不了的（桌面应用）只给官网链接。
// npm 包用本机 npm 自己的配置（源、全局目录都按本机 npm 设置走，代码里不写源地址）；找不到 npm 就提示先装 Node，不偷偷装。
// 测试：NOTCH_INSTALL_PREFIX=临时目录 时 npm 一律装到那个目录（npm --prefix），不动本机全局。

struct ExtTool: Identifiable, Hashable, Sendable {
    enum How: Hashable, Sendable {
        case npm(String)                 // npm 包名
        case script(String)              // 官方一行安装命令（bash -c 跑）
        case app(String)                 // 只能去官网装（链接）
        case manual(String)              // 没有公开的安装方式：只给一句怎么装
    }
    var id: String
    var name: String
    var cli: String
    var what: String
    var how: How
    var site: String
    /// 自己带更新命令的（kiro-cli update 这类），给更新按钮用
    var selfUpdate: [String]? = nil
    var runtime: AIRuntime? = nil
    /// 要用 node（npm 装的都要）
    var needsNode: Bool { if case .npm = how { return true }; return false }

    static let all: [ExtTool] = [
        ExtTool(id: "lingee-cli", name: "灵基命令行", cli: "lingee-cli", what: "灵基 AI（助手页签可切换，也可做默认 AI）",
                how: .npm("@lingee-ai/lingee-cli"), site: "https://www.npmjs.com/package/@lingee-ai/lingee-cli", runtime: .lingee),
        ExtTool(id: "kiro-cli", name: "Kiro CLI", cli: "kiro-cli", what: "Kiro AI；Kiro 对话的后台回复要用它",
                how: .script("curl -fsSL https://cli.kiro.dev/install | bash"), site: "https://kiro.dev/docs/cli/", selfUpdate: ["update"], runtime: .kiro),
        ExtTool(id: "orca", name: "Orca", cli: "orca", what: "AI 待办、回复 Orca 对话都靠它；用 Orca.app 里自带的 orca 命令",
                how: .app(OrcaApp.site), site: OrcaApp.site),
        ExtTool(id: "claude", name: "Claude Code", cli: "claude", what: "Anthropic 的 AI 命令行（只用于后台问答）",
                how: .script("curl -fsSL https://claude.ai/install.sh | bash"), site: "https://docs.anthropic.com/en/docs/claude-code/setup", selfUpdate: ["update"], runtime: .claude),
        ExtTool(id: "codex", name: "Codex", cli: "codex", what: "OpenAI 的 AI 命令行（只用于后台问答）",
                how: .npm("@openai/codex"), site: "https://developers.openai.com/codex/cli", runtime: .codex),
        ExtTool(id: "zcode", name: "ZCode", cli: "zcode", what: "智谱的桌面 AI 应用，桌宠用它自带的命令行（只用于后台问答）",
                how: .app("https://zcode.z.ai/"), site: "https://zcode.z.ai/en/docs/install", runtime: .zcode),
        ExtTool(id: BuildRuntime.toolId, name: "灵基 Build", cli: "linky", what: "助手里\(bossName)和 bot 可以选它来跑：用本机 Linky 命令行让灵基客户端里的 Build 发起对话（这个开关只管助手，不影响工作项页签）",
                how: .manual("按 Linky 的说明装好 linky 命令行，在终端运行 linky login 登录，并打开灵基客户端"), site: "", selfUpdate: ["update"]),
        ExtTool(id: "yzj-cli", name: "云之家命令行", cli: "yzj-cli", what: "在手机云之家里给自己发消息，交给\(bossName)处理（在上面「云之家」里开关）；装好后先在终端运行 yzj-cli auth login 登录",
                how: .npm("@yunzhijia/cli"), site: "https://www.npmjs.com/package/@yunzhijia/cli"),
    ]

    /// 给主人复制到终端跑的命令
    var manualCommand: String {
        switch how {
        case .npm(let p): "npm install -g \(p)@latest"
        case .script(let s): s
        case .app(let u): "open \(u)"
        case .manual(let s): s
        }
    }
}

/// 一个工具此刻的样子
struct ToolStatus: Hashable, Sendable {
    var path: String? = nil
    var version: String? = nil
    var note: String = ""      // 「用的是灵基客户端自带的」这类说明
    var managedByChatGPT = false
    var installed: Bool { path != nil }
}

enum Installer {
    static var testPrefix: String? { ProcessInfo.processInfo.environment["NOTCH_INSTALL_PREFIX"].flatMap { $0.isEmpty ? nil : $0 } }

    /// 检测一个工具（会跑 --version，别在主线程调）
    static func status(_ t: ExtTool) -> ToolStatus {
        if t.id == "orca" { return OrcaApp.detected ? ToolStatus(path: OrcaApp.exe, version: OrcaApp.version) : ToolStatus() }
        if t.id == BuildRuntime.toolId { return BuildRuntime.exe.map { ToolStatus(path: $0, version: ToolFinder.version($0, ["version"])) } ?? ToolStatus() }
        if let rt = t.runtime {
            guard let r = rt.resolveRaw() else { return ToolStatus() }
            if rt == .zcode { return ToolStatus(path: r.shown, version: ZCodeRuntime.version) }
            var s = ToolStatus(path: r.shown, version: ToolFinder.version(r.exe))
            if r.fallback && rt == .codex {
                s.managedByChatGPT = true
                s.note = "使用 ChatGPT 内置命令行，随 ChatGPT 更新"
            } else if r.fallback && rt == .lingee {
                s.note = "没找到 lingee-cli，用的是灵基客户端自带的命令行"
            }
            return s
        }
        guard let p = ToolFinder.find(t.cli) else { return ToolStatus() }
        return ToolStatus(path: p, version: ToolFinder.version(p))
    }

    /// 找本机 npm（常见目录 + 登录 shell 的 PATH）
    static func npm() -> String? { ToolFinder.find("npm") }

    /// 没有 npm 时怎么办
    static func nodeHint() -> String {
        ToolFinder.find("brew") != nil
            ? "本机没找到 Node.js（npm）。先装 Node：在终端运行 brew install node，或到 https://nodejs.org 下载安装，装好后回来点「重新检测」。"
            : "本机没找到 Node.js（npm）。先到 https://nodejs.org 下载安装 Node，装好后回来点「重新检测」。"
    }

    /// 安装/更新要跑的命令；nil = 只能手动（原因在 msg）
    struct Plan: Sendable { var exe: String; var args: [String]; var shown: String; var env: [String: String] }
    static func plan(_ t: ExtTool, update: Bool, current: ToolStatus) -> Result<Plan, InstallError> {
        // 已装且自带更新命令的：直接用它自己的更新（npm 装的除外，统一走 npm）
        if update, !t.needsNode, let u = t.selfUpdate, let p = current.path, current.note.isEmpty {
            return .success(Plan(exe: p, args: u, shown: ([t.cli] + u).joined(separator: " "), env: ActionProc.env(forExe: p)))
        }
        switch t.how {
        case .app(let u):
            return .failure(InstallError(msg: "\(t.name) 是桌面应用，要到官网下载安装：\(u)"))
        case .manual(let s):
            return .failure(InstallError(msg: s))
        case .script(let s):
            if testPrefix != nil { return .failure(InstallError(msg: "测试模式下不跑官方安装脚本（会装到本机）")) }
            return .success(Plan(exe: "/bin/bash", args: ["-c", s], shown: s, env: ActionProc.env()))
        case .npm(let pkg):
            guard let n = npm() else { return .failure(InstallError(msg: nodeHint())) }
            let nodeDir = (ToolFinder.realPath(n) as NSString).deletingLastPathComponent
            var env = ActionProc.env(forExe: n)
            env["PATH"] = ToolFinder.pathValue(first: [(n as NSString).deletingLastPathComponent, nodeDir])
            // 装在哪：已经装过的照原来的 npm 目录装（免得装出两份）；测试时装到临时目录
            var args = ["install", "-g", pkg + "@latest", "--no-fund", "--no-audit"]
            var prefix = testPrefix
            if prefix == nil, let p = current.path, current.note.isEmpty, let pre = ToolFinder.npmPrefix(of: p) { prefix = pre }
            if let pre = prefix { args += ["--prefix", pre] }
            let shown = "npm " + args.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
            return .success(Plan(exe: n, args: args, shown: shown, env: env))
        }
    }
}

struct InstallError: Error, Sendable { var msg: String }

/// 安装过程（给设置页显示）
struct InstallJob: Sendable {
    enum Phase: Sendable { case running, ok, failed }
    var phase: Phase = .running
    var command: String = ""
    var output: String = ""
    var error: String? = nil
    var update = false
}

@MainActor
final class ToolsStore: ObservableObject {
    static let shared = ToolsStore()
    @Published var status: [String: ToolStatus] = [:]
    @Published var checking = false
    @Published var jobs: [String: InstallJob] = [:]
    /// 默认 AI 变了、装了新的，大家刷新
    @Published var tick = 0
    /// 正在检测能不能用的
    @Published var healthChecking: Set<AIRuntime> = []
    private var procs: [String: Process] = [:]
    private var healthQueue: [AIRuntime] = []
    private var healthRunning = false

    /// 检测装了的 AI 能不能用：force = 全部重测，否则只测没有有效结果的。后台一个一个来
    func checkHealth(force: Bool = false, only: [AIRuntime]? = nil) {
        let list = (only ?? AIRuntime.allCases).filter { $0.installed && (force || HealthCache.get($0) == nil) }
        for rt in list where !healthQueue.contains(rt) && !healthChecking.contains(rt) { healthQueue.append(rt) }
        guard !healthRunning else { return }
        healthRunning = true
        Task {
            while !self.healthQueue.isEmpty {
                let rt = self.healthQueue.removeFirst()
                self.healthChecking.insert(rt)
                let h = await HealthCheck.check(rt)
                HealthCache.set(rt, h)
                self.healthChecking.remove(rt)
                self.tick += 1
            }
            self.healthRunning = false
        }
    }

    /// 设置页的开关：改了马上生效、自动记下。没装的打不开。
    /// 关掉的是默认 AI 或助手页签正在用的：换成剩下开着的第一个（能用的优先）；一个都不剩就回到自动，各处会提示去打开
    func setEnabled(_ t: ExtTool, _ on: Bool) {
        if on && !ToolSwitch.detected(t.id) { return }
        ToolSwitch.set(t.id, on)
        if let rt = t.runtime {
            if on {
                checkHealth(only: [rt])
            } else {
                if AIPrefs.chosen == rt {
                    let left = AIRuntime.allCases.filter { $0.installed }
                    AIPrefs.chosen = left.first { !HealthCache.unusable($0) } ?? left.first
                }
                let a = AssistantStore.shared
                if a.backend.runtime == rt, !a.busy, let f = AssistBackend.available.first { a.backend = f }
            }
        }
        if t.id == "yzj-cli" { YzjSelfChat.shared.refresh() }
        if t.id == BuildRuntime.toolId {
            if on { checkBuild(force: true) }
            else { let a = AssistantStore.shared; if a.backend == .build, !a.busy, let f = AssistBackend.available.first { a.backend = f } }
        }
        tick += 1
    }

    /// 灵基 Build 能不能用（查一次 Build 能选的智能体；没登录、本机 Build 查不到智能体算不能用）
    @Published var buildChecking = false
    func checkBuild(force: Bool = false) {
        guard BuildRuntime.on, !buildChecking, force || BuildRuntime.health == nil else { return }
        buildChecking = true
        Task {
            await BuildRuntime.checkHealth()
            self.buildChecking = false
            self.tick += 1
            let a = AssistantStore.shared
            if a.backend == .build, BuildRuntime.unusable, !a.busy, let f = AssistBackend.available.first { a.backend = f }
        }
    }

    /// 「试一下」的结果也记下来
    func record(_ rt: AIRuntime, _ o: AIOut) {
        var h = HealthCheck.fromAnswer(o)
        h.path = rt.resolveRaw()?.shown ?? ""
        HealthCache.set(rt, h)
        tick += 1
    }

    var installedRuntimes: [AIRuntime] { AIRuntime.allCases.filter { rt in ExtTool.all.first { $0.runtime == rt }.flatMap { status[$0.id]?.installed } ?? rt.installed } }

    func check(refreshShell: Bool = false) {
        guard !checking else { return }
        checking = true
        Task.detached {
            if refreshShell { ToolFinder.refresh() } else { ToolFinder.clearCache() }
            let out = await withTaskGroup(of: (String, ToolStatus).self) { g -> [String: ToolStatus] in
                for t in ExtTool.all { g.addTask { (t.id, Installer.status(t)) } }
                var m: [String: ToolStatus] = [:]
                for await (k, v) in g { m[k] = v }
                return m
            }
            await MainActor.run {
                self.status = out
                self.checking = false
                self.tick += 1
                // 点了「重新检测」：能不能用也全部重测
                self.checkHealth(force: refreshShell)
                self.checkBuild(force: refreshShell)
            }
        }
    }

    func install(_ t: ExtTool) {
        guard jobs[t.id]?.phase != .running else { return }
        let cur = status[t.id] ?? ToolStatus()
        let update = cur.installed
        switch Installer.plan(t, update: update, current: cur) {
        case .failure(let e):
            jobs[t.id] = InstallJob(phase: .failed, command: t.manualCommand, output: "", error: e.msg, update: update)
        case .success(let p):
            jobs[t.id] = InstallJob(phase: .running, command: p.shown, output: "", update: update)
            let id = t.id
            Task {
                let r = await Self.stream(p, onOutput: { s in
                    Task { @MainActor in
                        guard var j = self.jobs[id] else { return }
                        j.output = String((j.output + s).suffix(6000))
                        self.jobs[id] = j
                    }
                }, register: { pr in Task { @MainActor in self.procs[id] = pr } })
                self.procs[id] = nil
                // npm 装的：记下 npm 全局目录的 bin（不在常见位置时也找得到）
                if r.code == 0, t.needsNode, Installer.testPrefix == nil {
                    let g = await ActionProc.run(p.exe, ["prefix", "-g"], cwd: NSTemporaryDirectory(), env: p.env, timeout: 20)
                    let pre = p.args.firstIndex(of: "--prefix").map { p.args[$0 + 1] }
                        ?? String(decoding: g.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if pre.hasPrefix("/") { ToolFinder.remember(pre + "/bin") }
                }
                // 装完立刻重新检测
                ToolFinder.clearCache()
                let st = await Task.detached { Installer.status(t) }.value
                self.status[id] = st
                self.tick += 1
                if let rt = t.runtime, st.installed { self.checkHealth(force: true, only: [rt]) }
                guard var j = self.jobs[id] else { return }
                if r.code == 0 && st.installed {
                    j.phase = .ok
                } else if r.code == 0 && Installer.testPrefix != nil {
                    j.phase = .ok   // 测试模式装在临时目录，本机查不到是对的
                } else {
                    j.phase = .failed
                    j.error = Self.reason(r.code, r.timedOut, j.output, installedButMissing: r.code == 0)
                    if j.command != t.manualCommand { j.command = t.manualCommand }
                }
                self.jobs[id] = j
            }
        }
    }

    func stop(_ id: String) { procs[id]?.terminate() }
    func dismiss(_ id: String) { jobs[id] = nil }

    /// 失败原因说人话
    nonisolated static func reason(_ code: Int32, _ timedOut: Bool, _ out: String, installedButMissing: Bool) -> String {
        if timedOut { return "超过 10 分钟没装完，已停止。可能是网络慢，换个网络或复制下面的命令到终端里装。" }
        if installedButMissing { return "命令跑完了，但还是找不到这个工具。可能装到了不在常见位置的目录：在终端运行下面的命令看看输出，装好后点「重新检测」。" }
        let low = out.lowercased()
        if low.contains("eacces") || low.contains("permission denied") { return "没有权限写入 npm 的全局目录（退出码 \(code)）。可以把 npm 全局目录改到自己家目录下，或复制下面的命令到终端里装。" }
        if low.contains("enotfound") || low.contains("etimedout") || low.contains("econnrefused") || low.contains("could not resolve") || low.contains("network") {
            return "连不上下载地址（退出码 \(code)），检查网络或本机 npm 的源设置（npm config get registry）。"
        }
        if low.contains("e404") || low.contains("404 not found") { return "本机 npm 的源里找不到这个包（退出码 \(code)），检查 npm config get registry 是不是指向能找到它的源。" }
        return "没装成（退出码 \(code)），看上面的输出，或复制下面的命令到终端里装。"
    }

    struct StreamResult: Sendable { var code: Int32; var timedOut: Bool }
    /// 跑安装命令，边跑边把输出交出来
    nonisolated static func stream(_ p: Installer.Plan, timeout: TimeInterval = 600, onOutput: @escaping @Sendable (String) -> Void,
                                   register: @escaping @Sendable (Process) -> Void = { _ in }) async -> StreamResult {
        await withCheckedContinuation { cont in
            let pr = Process()
            pr.executableURL = URL(fileURLWithPath: p.exe)
            pr.arguments = p.args
            pr.environment = p.env
            pr.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            pr.standardInput = FileHandle.nullDevice
            let o = Pipe()
            pr.standardOutput = o; pr.standardError = o
            o.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; return }
                onOutput(AI.clean(String(decoding: d, as: UTF8.self)))
            }
            final class Flag: @unchecked Sendable { var v = false }
            let flag = Flag()
            let killer = DispatchWorkItem { flag.v = true; pr.terminate() }
            pr.terminationHandler = { x in
                killer.cancel()
                o.fileHandleForReading.readabilityHandler = nil
                let rest = o.fileHandleForReading.readDataToEndOfFile()
                if !rest.isEmpty { onOutput(AI.clean(String(decoding: rest, as: UTF8.self))) }
                cont.resume(returning: StreamResult(code: x.terminationStatus, timedOut: flag.v))
            }
            do {
                try pr.run()
                register(pr)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            } catch {
                onOutput("启动失败：\(error.localizedDescription)\n")
                cont.resume(returning: StreamResult(code: -1, timedOut: false))
            }
        }
    }
}
