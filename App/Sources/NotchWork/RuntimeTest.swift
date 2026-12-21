import AppKit
import SwiftUI

/// 测试用：NOTCH_RUNTIME_TEST=unit|install|real|acp|snap（必须配合 NOTCH_HOME 指到临时目录）
///   unit：不联网、不调 AI。用临时目录里的假命令核对：统一查找、各运行环境的参数、默认 AI 怎么选、助手能切哪些、
///         安装命令怎么拼、失败原因、输出怎么判断（没登录、退出码不为 0）、动作追问。
///   install：真的用本机 npm 把 yzj-cli 装到临时目录（npm --prefix），走一遍设置页的安装流程，不动本机全局；
///            另外只看官方安装脚本的地址能不能打开（不执行）。
///   real：本机装了的每个 AI 真跑一次「读文件」的只读问答，打印结果（没登录之类只报告，不算失败）。
///   acp：本机装了的、支持 ACP 的每个底层只做握手（initialize + session/new），不发问题。
///   popup：弹窗的助手页签只列本机装好的：先一个都没装（提示 + 打开设置的入口），再假装在设置里装好两个，看列表马上出现它们；
///          设了 NOTCH_RUNTIME_SNAP=目录 时把两种样子渲染成图。
///   snap：把设置页的「默认 AI」「外部工具」渲染成图（NOTCH_RUNTIME_SNAP=目录），含安装中、失败的样子。
@MainActor
enum RuntimeTest {
    static var fails = 0
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if !ok { fails += 1 }
        print((ok ? "  ✓ " : "  ✗ ") + name + (ok ? "" : "  —— " + detail()))
    }

    static func run(_ mode: String, done: @escaping (Int32) -> Void) {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["NOTCH_HOME"], home.hasPrefix("/tmp") || home.hasPrefix("/private") || home.contains("/T/") else {
            print("[runtime] 要把 NOTCH_HOME 指到临时目录再跑"); done(2); return
        }
        ActionStore.shared.quiet = true
        Task {
            switch mode {
            case "unit": unit(home)
            case "install": await install(home)
            case "real": await real(home)
            case "acp": await acp(home)
            case "snap": await snap(env["NOTCH_RUNTIME_SNAP"] ?? home); done(0); return
            case "docsgate": await DocsGateTest.unit()
            case "health": await health(); print("  弹窗能切换的：" + AssistBackend.available.map(\.label).joined(separator: "、")); await shotPopup(env["NOTCH_RUNTIME_SNAP"], "popup-usable.png"); print("  选着的：" + AssistantStore.shared.backend.label)
            case "popup": await popup(home, env["NOTCH_RUNTIME_SNAP"] ?? home)   // 要真渲染一次页签才会自动换
            default: print("[runtime] 不认识的模式 \(mode)"); done(2); return
            }
            print(fails == 0 ? "[runtime] 全部通过" : "[runtime] \(fails) 项没通过")
            done(fails == 0 ? 0 : 1)
        }
    }

    // MARK: 假命令

    static func fake(_ dir: String, _ name: String, _ body: String = "echo \"$0 1.2.3\"") {
        let p = (dir as NSString).appendingPathComponent(name)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? ("#!/bin/sh\n" + body + "\n").write(toFile: p, atomically: true, encoding: .utf8)
        chmod(p, 0o755)
    }

    static func out(_ s: String, err: String = "", code: Int32 = 0) -> ActionProc.Out {
        ActionProc.Out(code: code, out: Data(s.utf8), err: Data(err.utf8), timedOut: false, cancelled: false)
    }

    // MARK: unit

    static func unit(_ home: String) {
        let fm = FileManager.default
        let bin = home + "/fakebin", apps = home + "/Apps"
        try? fm.removeItem(atPath: bin); try? fm.removeItem(atPath: apps)
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: apps, withIntermediateDirectories: true)
        AIRuntime.appsRoot = apps
        ToolFinder.setTestDirs([bin], only: true)
        UserDefaults.standard.removeObject(forKey: AIPrefs.key)

        print("[runtime] 一个都没装")
        check("没有任何 AI 时默认 AI 为空", AIPrefs.current() == nil)
        check("没有任何 AI 时提示指向设置里的安装", AIPrefs.noneMsg.contains("设置 → 外部工具"))
        check("助手页签没有可切换的", AssistBackend.available.isEmpty)
        check("找不到 npm", Installer.npm() == nil)
        if case .failure(let e) = Installer.plan(ExtTool.all.first { $0.id == "yzj-cli" }!, update: false, current: ToolStatus()) {
            check("没有 npm 时不装，提示先装 Node", e.msg.contains("Node") && e.msg.contains("nodejs.org"), e.msg)
        } else { check("没有 npm 时不装，提示先装 Node", false, "居然给了安装命令") }

        let codexTool = ExtTool.all.first { $0.id == "codex" }!
        let bundledBin = apps + "/ChatGPT.app/Contents/Resources/codex-cli/bin"
        try? fm.createDirectory(atPath: bundledBin, withIntermediateDirectories: true)
        fake(bundledBin, "codex", "echo 'codex-cli 0.179.0-alpha.5.1'")
        let bundledStatus = Installer.status(codexTool)
        check("ChatGPT 内置 Codex：设置和执行路径一致", bundledStatus.managedByChatGPT && bundledStatus.version == "0.179.0-alpha.5.1" && bundledStatus.path == bundledBin + "/codex" && AIRuntime.codex.resolve()?.exe == bundledStatus.path)
        chmod(bundledBin + "/codex", 0o644)
        check("不可执行的内置 Codex 不算已装", !Installer.status(codexTool).installed)
        chmod(bundledBin + "/codex", 0o755)
        fake(bin, "codex")
        ToolFinder.clearCache()
        let globalStatus = Installer.status(codexTool)
        check("全局 Codex 优先于 ChatGPT 内置版本", globalStatus.path == bin + "/codex" && !globalStatus.managedByChatGPT)
        try? fm.removeItem(atPath: bundledBin + "/codex")
        try? fm.removeItem(atPath: bin + "/codex")
        ToolFinder.clearCache()
        print("[runtime] 统一查找")
        fake(bin, "claude", "echo '2.1.211 (Claude Code)'")
        fake(bin, "gemini")
        ToolFinder.clearCache()
        check("在查找目录里找到 claude", ToolFinder.find("claude") == bin + "/claude", ToolFinder.find("claude") ?? "nil")
        check("没有的命令返回空", ToolFinder.find("codex") == nil)
        check("版本号从输出里挑出来", ToolFinder.version(bin + "/claude") == "2.1.211", ToolFinder.version(bin + "/claude") ?? "nil")
        check("版本号：带前缀的也能挑", ToolFinder.pickVersion("kiro-cli 3.10.2\n") == "3.10.2")
        let pv = ToolFinder.pathValue(first: ["/x/first"], base: "/usr/bin")
        check("给子进程的 PATH：自己的目录在最前、查找目录都在", pv.hasPrefix("/x/first:" + bin) && pv.hasSuffix("/usr/bin"), pv)
        // npm 全局目录里的包
        let pre = home + "/npmglobal"
        try? fm.createDirectory(atPath: pre + "/lib/node_modules/@x/cli/bin", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: pre + "/bin", withIntermediateDirectories: true)
        fake(pre + "/lib/node_modules/@x/cli/bin", "cli.js")
        try? fm.removeItem(atPath: pre + "/bin/xcli")
        try? fm.createSymbolicLink(atPath: pre + "/bin/xcli", withDestinationPath: "../lib/node_modules/@x/cli/bin/cli.js")
        check("认出装在哪个 npm 全局目录", ToolFinder.npmPrefix(of: pre + "/bin/xcli") == ToolFinder.realPath(pre), ToolFinder.npmPrefix(of: pre + "/bin/xcli") ?? "nil")
        check("不是 npm 装的认不出前缀", ToolFinder.npmPrefix(of: bin + "/claude") == nil)

        print("[runtime] 默认 AI 怎么选")
        check("自动：本机第一个装了的（按 Kiro、灵基、Claude…的顺序）", AIPrefs.current() == .claude, "\(String(describing: AIPrefs.current()))")
        AIPrefs.chosen = .gemini
        check("选了装着的就用它", AIPrefs.current() == .gemini)
        AIPrefs.chosen = .codex
        check("选了没装的，暂用第一个装了的", AIPrefs.current() == .claude)
        AIPrefs.chosen = nil
        fake(bin, "kiro-cli"); ToolFinder.clearCache()
        check("装了 Kiro 就排第一", AIPrefs.current() == .kiro)

        print("[runtime] 助手页签能切哪些")
        check("装了 Kiro、Gemini：可切 Kiro、Gemini（Claude 不支持 ACP 不在里面）", AssistBackend.available == [.kiro, .gemini], "\(AssistBackend.available)")
        check("Gemini 用 --acp 启动", AssistBackend.gemini.command?.args == ["--acp"])
        check("Kiro 用 acp 启动", AssistBackend.kiro.command?.args == ["acp"])
        check("没装 lingee-cli 也没有灵基客户端：灵基不可用", AssistBackend.lingee.command == nil)
        let lb = apps + "/金蝶灵基.app/Contents/Resources/bin"
        fake(lb, "lingeebuild")
        let lc = AssistBackend.lingee.command
        check("找不到 lingee-cli 时回退到灵基客户端自带的程序", lc?.exe == lb + "/lingeebuild" && lc?.fallback == true && lc?.args == ["acp"], "\(String(describing: lc))")
        fake(bin, "lingee-cli"); ToolFinder.clearCache()
        let lc2 = AssistBackend.lingee.command
        check("有 lingee-cli 时优先用它（acp --hide-thinking）", lc2?.exe == bin + "/lingee-cli" && lc2?.fallback == false && lc2?.args == ["acp", "--hide-thinking"])
        check("Cursor：叫 agent 但不是 Cursor 的不认", { fake(bin, "agent"); ToolFinder.clearCache(); return !AIRuntime.cursor.installed }())
        check("ZCode：没有 ZCode.app 时不可用", !AIRuntime.zcode.installed)

        print("[runtime] 能不能用")
        HealthCache.memoryOnly = true; HealthCache.clear()
        let gpath = AIRuntime.gemini.resolve()?.shown ?? ""
        check("没检测过的先算能用（弹窗里照常列）", AssistBackend.available.contains(.gemini))
        HealthCache.set(.gemini, AIHealth(state: .unusable, reason: "没登录", path: gpath))
        check("检测出不可用的不进弹窗列表", !AssistBackend.available.contains(.gemini) && AssistBackend.available.contains(.kiro), "\(AssistBackend.available)")
        HealthCache.set(.kiro, AIHealth(state: .unusable, reason: "没登录", path: AIRuntime.kiro.resolve()?.shown ?? ""))
        check("自动默认 AI 跳过不可用的（Kiro 不可用 → 灵基）", AIPrefs.current() == .lingee, "\(String(describing: AIPrefs.current()))")
        HealthCache.set(.kiro, AIHealth(state: .unusable, reason: "x", at: Date().addingTimeInterval(-13 * 3600), path: AIRuntime.kiro.resolve()?.shown ?? ""))
        check("超过 12 小时的结果作废，重新算能用", HealthCache.get(.kiro) == nil && AssistBackend.available.contains(.kiro))
        HealthCache.set(.gemini, AIHealth(state: .unusable, reason: "x", path: "/别的位置/gemini"))
        check("换了安装位置结果作废", HealthCache.get(.gemini) == nil)
        HealthCache.set(.gemini, AIHealth(state: .unknown, reason: "检测超时", path: gpath))
        check("检测超时不算不可用", !HealthCache.unusable(.gemini))
        HealthCache.clear()
        check("登录状态命令：没登录", HealthCheck.judge(.kiro, out("Not logged in. Run kiro-cli login", code: 1)).reason.contains("kiro-cli login"))
        check("登录状态命令：正常", HealthCheck.judge(.kiro, out("Logged in with Builder ID")).state == .ok)
        check("登录状态命令：别的错误写出退出码", HealthCheck.judge(.lingee, out("", err: "Error: service unreachable", code: 2)).reason.contains("退出码 2"))
        check("登录状态命令：超时算不确定", HealthCheck.judge(.cursor, ActionProc.Out(code: 15, out: Data(), err: Data(), timedOut: true, cancelled: false)).state == .unknown)
        let ocBad = HealthCheck.opencodeVerdict(model: "zhipuai-coding-plan/glm-4.7", models: "opencode/a\nzhipuai-coding-plan/glm-5.4\n")
        check("OpenCode 配置的模型不在可用列表：不可用并写明模型", ocBad.state == .unusable && ocBad.reason.contains("glm-4.7"))
        check("OpenCode 模型在列表里：能用", HealthCheck.opencodeVerdict(model: "opencode/a", models: "opencode/a\n").state == .ok)
        check("问一句：没登录算不可用", HealthCheck.fromAnswer(AIRunner.interpret(.gemini, out("Opening authentication page in your browser."))).state == .unusable)
        check("账号停用说人话", HealthCheck.fromAnswer(AIOut(runtime: .gemini, error: "Gemini CLI 没跑成功（退出码 1）：Error: This client is no longer supported for Gemini Code Assist")).reason.hasPrefix("账号不能用了"))
        check("问一句：答出来算能用", HealthCheck.fromAnswer(AIRunner.interpret(.qwen, out("OK"))).state == .ok)

        print("[runtime] 一次性问答的参数")
        let ro = ["fs_read", "grep", "glob"], rw = ["fs_read", "fs_write", "execute_bash"]
        let q = "问题"
        func a(_ r: AIRuntime, _ t: [String], fb: Bool = false) -> [String] { r.oneShotArgs(prompt: q, tools: t, fallback: fb) }
        check("Kiro：--v2 + 工具名单 + stream-json", a(.kiro, ro) == ["chat", "--no-interactive", "--v2", "--trust-tools=fs_read,grep,glob", "--output-format", "stream-json", q])
        check("灵基只读：不问人、文字输出、不出沙盒", a(.lingee, ro) == ["run", "--unattended", "--output", "text", "--", q])
        check("灵基要写：出沙盒、放开授权", a(.lingee, rw).contains("danger-full-access") && a(.lingee, rw).contains("allow"))
        check("灵基客户端程序只读：plan 智能体", a(.lingee, ro, fb: true) == ["run", "--agent", "plan", "--", q])
        check("Claude 只读：只放开 Read/Grep/Glob/LS", a(.claude, ro) == ["-p", "--output-format", "text", "--allowedTools", "Read,Grep,Glob,LS", "--", q], a(.claude, ro).joined(separator: " "))
        check("Claude 要写：放开 Edit/Write/Bash", a(.claude, rw)[4] == "Read,Edit,Write,Bash", a(.claude, rw)[4])
        check("Codex 只读：read-only 沙盒", a(.codex, ro).contains("read-only") && a(.codex, ro).first == "exec" && a(.codex, ro).contains("--skip-git-repo-check"))
        check("Codex 要写：danger-full-access", a(.codex, rw).contains("danger-full-access"))
        check("Gemini 只读：plan 模式", a(.gemini, ro) == ["--prompt", q, "--output-format", "text", "--approval-mode", "plan"])
        check("Gemini 要写：yolo", a(.gemini, rw).last == "yolo")
        check("Qwen 和 Gemini 同一套", a(.qwen, ro) == a(.gemini, ro))
        check("OpenCode 只读：plan 智能体", a(.opencode, ro) == ["run", "--agent", "plan", "--", q])
        check("OpenCode 要写：跳过授权", a(.opencode, rw).contains("--dangerously-skip-permissions"))
        check("Cursor 只读：不加 --force", a(.cursor, ro) == ["-p", "--output-format", "text", q])
        check("Cursor 要写：加 --force", a(.cursor, rw).contains("--force"))
        check("ZCode 只读：plan，要写：yolo", a(.zcode, ro).suffix(2) == ["--mode", "plan"] && a(.zcode, rw).last == "yolo")
        check("查网页也算只读", AIRuntime.isReadOnly(["fs_read", "web_fetch", "web_search"]) && !AIRuntime.isReadOnly(["fs_read", "execute_bash"]))

        print("[runtime] 输出怎么判断")
        let g = AIRunner.interpret(.gemini, out("Opening authentication page in your browser. Do you want to continue? [Y/n]: "))
        check("Gemini 没登录（退出码 0）也认出来", g.error?.contains("还没登录") == true && g.error?.contains("gemini") == true, g.error ?? "nil")
        let oc = AIRunner.interpret(.opencode, out("", err: "> plan · x\n      at runLoop (/x.js:1)\nError: Model not found: x/y."))
        check("OpenCode 没回答：错误里挑出 Error 那行", oc.problem?.contains("Model not found") == true, oc.problem ?? "nil")
        let bad = AIRunner.interpret(.lingee, out("半截", err: "boom", code: 6))
        check("退出码不为 0 算没跑成功", bad.error?.contains("退出码 6") == true)
        let okc = AIRunner.interpret(.claude, out("hello\n"))
        check("正常回答：取出文字", okc.problem == nil && okc.text == "hello")
        let k = AIRunner.interpret(.kiro, out(#"{"type":"runFinished","data":{"sessionId":"s1","status":"success","finalText":"OK"}}"# + "\n"))
        check("Kiro：从 stream-json 里取回答和对话编号", k.text == "OK" && k.sessionId == "s1" && k.problem == nil)

        print("[runtime] 动作追问")
        var r = ActionRun(id: "r", cardId: "c", cardName: "n", icon: "x", startedAt: Date())
        check("老记录（没写 AI）当作 Kiro，没有对话编号不能追问", r.runtime == .kiro && !r.hasChat)
        r.ai = "claude"; r.turns = [ActionTurn(role: "user", text: "问一", at: Date()), ActionTurn(role: "assistant", text: "答一", at: Date())]
        check("别的 AI：有回答就能追问", r.hasChat)
        let rp = AIRunner.replayPrompt(r.turns!, "追问二")
        check("追问时把前面几轮带上", rp.contains("问一") && rp.contains("答一") && rp.hasSuffix("追问二"))
        r.mode = "script"
        check("脚本动作不能追问", !r.hasChat)

        print("[runtime] 安装命令")
        let tools = Dictionary(uniqueKeysWithValues: ExtTool.all.map { ($0.id, $0) })
        check("至少列出 lingee-cli、yzj-cli、kiro-cli 和各运行环境", ["lingee-cli", "yzj-cli", "kiro-cli", "claude", "codex", "gemini", "opencode", "qwen", "cursor-agent", "zcode"].allSatisfy { tools[$0] != nil })
        fake(bin, "npm")
        ToolFinder.clearCache()
        if case .success(let p) = Installer.plan(tools["yzj-cli"]!, update: false, current: ToolStatus()) {
            check("npm 装：用找到的 npm，install -g 包名@latest", p.exe == bin + "/npm" && p.args.prefix(3) == ["install", "-g", "@yunzhijia/cli@latest"], p.shown)
            check("npm 装：代码里不指定源（用本机 npm 配置）", !p.args.contains { $0.contains("registry") })
            check("测试时装到临时目录", Installer.testPrefix == nil || p.args.suffix(2) == ["--prefix", Installer.testPrefix!])
            check("npm 装：npm 所在目录在 PATH 最前（找得到 node）", (p.env["PATH"] ?? "").hasPrefix(bin))
        } else { check("npm 装：拼出命令", false) }
        if Installer.testPrefix == nil {
            if case .success(let p) = Installer.plan(tools["lingee-cli"]!, update: true, current: ToolStatus(path: pre + "/bin/xcli")) {
                check("更新：照原来的 npm 目录装（不装出第二份）", p.args.suffix(2) == ["--prefix", ToolFinder.realPath(pre)], p.shown)
            }
        }
        if case .success(let p) = Installer.plan(tools["kiro-cli"]!, update: true, current: ToolStatus(path: bin + "/kiro-cli")) {
            check("自带更新命令的用它自己的（kiro-cli update）", p.exe == bin + "/kiro-cli" && p.args == ["update"])
        } else { check("自带更新命令的用它自己的", false) }
        if case .failure(let e) = Installer.plan(tools["zcode"]!, update: false, current: ToolStatus()) {
            check("桌面应用不给按钮，给官网", e.msg.contains("https://"))
        }
        check("手动命令：npm 包", tools["lingee-cli"]!.manualCommand == "npm install -g @lingee-ai/lingee-cli@latest")
        check("手动命令：官方脚本", tools["kiro-cli"]!.manualCommand.hasPrefix("curl -fsSL https://cli.kiro.dev/install"))
        check("失败原因：没权限", ToolsStore.reason(243, false, "npm error code EACCES", installedButMissing: false).contains("没有权限"))
        check("失败原因：连不上", ToolsStore.reason(1, false, "getaddrinfo ENOTFOUND registry", installedButMissing: false).contains("连不上"))
        check("失败原因：源里没有", ToolsStore.reason(1, false, "npm error 404 Not Found - GET", installedButMissing: false).contains("找不到这个包"))
        check("失败原因：超时", ToolsStore.reason(15, true, "", installedButMissing: false).contains("10 分钟"))

        AIRuntime.appsRoot = "/Applications"
        ToolFinder.setTestDirs([])
    }

    // MARK: install（npm --prefix 临时目录）

    static func install(_ home: String) async {
        guard let pre = Installer.testPrefix else { print("  ✗ 要设 NOTCH_INSTALL_PREFIX"); fails += 1; return }
        guard let npm = Installer.npm() else { print("  - 本机没有 npm，跳过"); return }
        print("[runtime] 用本机 npm（\(npm)）把 yzj-cli 装到临时目录 \(pre)")
        let reg = await ActionProc.run(npm, ["config", "get", "registry"], cwd: home, env: ActionProc.env(forExe: npm), timeout: 30)
        print("  本机 npm 的源：" + String(decoding: reg.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        let s = ToolsStore.shared
        let t = ExtTool.all.first { $0.id == "yzj-cli" }!
        s.status[t.id] = ToolStatus()   // 当作没装
        s.install(t)
        check("开始安装，界面显示进行中", s.jobs[t.id]?.phase == .running)
        let ok = await Hub.wait(300) { s.jobs[t.id]?.phase != .running }
        let j = s.jobs[t.id]
        print("  命令：" + (j?.command ?? ""))
        print("  输出最后几行：" + (j?.output.split(separator: "\n").suffix(3).joined(separator: " | ") ?? ""))
        check("5 分钟内装完", ok)
        check("装成功", j?.phase == .ok, j?.error ?? "")
        let exe = pre + "/bin/yzj-cli"
        check("装在临时目录里", FileManager.default.isExecutableFile(atPath: exe))
        if FileManager.default.isExecutableFile(atPath: exe) {
            ToolFinder.setTestDirs([pre + "/bin"])
            check("装完重新检测找得到", ToolFinder.find("yzj-cli") == exe, ToolFinder.find("yzj-cli") ?? "nil")
            let v = ToolFinder.version(exe)
            check("能跑出版本号", v != nil, "nil")
            print("  版本：\(v ?? "-")")
            ToolFinder.setTestDirs([])
        }
        print("[runtime] 官方安装脚本的地址（只看能不能打开，不执行）")
        for t in ExtTool.all {
            guard case .script(let sc) = t.how, let r = sc.range(of: "https://[^ |]+", options: .regularExpression) else { continue }
            let url = String(sc[r])
            let o = await ActionProc.run("/usr/bin/curl", ["-fsSIL", "--max-time", "20", "-o", "/dev/null", "-w", "%{http_code}", url], cwd: home, env: ActionProc.env(), timeout: 30)
            let code = String(decoding: o.out, as: UTF8.self)
            print("  \(o.code == 0 ? "✓" : "?") \(t.name)：\(url) → \(code.isEmpty ? "打不开" : code)")
        }
    }

    // MARK: health（真跑本机装了的每个 AI 的「能不能用」检测）

    static func health() async {
        HealthCache.memoryOnly = true
        for rt in AIRuntime.allCases {
            guard let r = rt.resolve() else { print("  - \(rt.label)：本机没装"); continue }
            let t0 = Date()
            let h = await HealthCheck.check(rt)
            HealthCache.set(rt, h)
            let s = String(format: "%.1f", Date().timeIntervalSince(t0))
            print("  \(h.state == .ok ? "✓ 能用" : h.state == .unusable ? "✗ 不可用" : "? 不确定") \(rt.label)（\(r.shown)）\(s) 秒" + (h.reason.isEmpty ? "" : "：" + h.reason))
        }
    }

    // MARK: real

    static func real(_ home: String) async {
        let d = home + "/realtest"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        try? "hello-notchwork".write(toFile: d + "/a.txt", atomically: true, encoding: .utf8)
        let only = ProcessInfo.processInfo.environment["NOTCH_RUNTIME_ONLY"].map { $0.split(separator: ",").map(String.init) }
        for rt in AIRuntime.allCases {
            if let only, !only.contains(rt.rawValue) { continue }
            guard let r = rt.resolve() else { print("  - \(rt.label)：本机没装，未实测"); continue }
            let t0 = Date()
            let o = await AIRunner.run(rt, "读一下当前目录的 a.txt，只回复它的内容，不要别的字", tools: ["fs_read", "grep", "glob"], cwd: d, timeout: 180)
            let s = Int(Date().timeIntervalSince(t0))
            let ok = o.problem == nil && o.text.contains("hello-notchwork")
            print("  \(ok ? "✓" : "?") \(rt.label)（\(r.shown)\(r.fallback ? "，兜底" : "")）\(s) 秒：" + (o.timedOut ? "超时" : (o.problem ?? String(o.text.prefix(80)))))
        }
    }

    // MARK: acp

    static func acp(_ home: String) async {
        let d = home + "/acptest"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        let only = ProcessInfo.processInfo.environment["NOTCH_RUNTIME_ONLY"].map { $0.split(separator: ",").map(String.init) }
        for b in AssistBackend.allCases {
            if let only, !only.contains(b.rawValue) { continue }
            guard let c = b.command else { print("  - \(b.label)：本机没装，未实测"); continue }
            let conn = ACPConn(b)
            do {
                try conn.start(cwd: d)
                try await conn.initialize()
                let sid = try await conn.newSession(cwd: d, system: "测试")
                print("  ✓ \(b.label)（\(c.exe) \(c.args.joined(separator: " "))）握手成功，会话 \(sid.prefix(12))")
                conn.close(sid)
            } catch {
                print("  ? \(b.label)（\(c.exe) \(c.args.joined(separator: " "))）没握手成功：\(error.localizedDescription.prefix(200))")
            }
            conn.stop()
        }
    }

    // MARK: popup

    static func shotPopup(_ dir: String?, _ name: String) async {
        guard let dir else { return }
        let m = NotchModel(); m.tab = 6
        let w: CGFloat = 440, h: CGFloat = 420
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: NotchExpanded(model: m, store: Store.shared).frame(width: w, height: h)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.contentView = host; win.alphaValue = 0; win.orderFront(nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            print("[runtime] 截图：\(name)")
        }
        win.orderOut(nil)
    }

    static func popup(_ home: String, _ snapDir: String?) async {
        let bin = home + "/fakebin-popup", apps = home + "/Apps-popup"
        try? FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: apps, withIntermediateDirectories: true)
        AIRuntime.appsRoot = apps
        ToolFinder.setTestDirs([bin], only: true)
        let a = AssistantStore.shared
        a.backend = .kiro
        print("[runtime] 一个都没装")
        check("弹窗可切换的列表为空", AssistBackend.available.isEmpty)
        await shotPopup(snapDir, "popup-none.png")
        print("[runtime] 在设置里装好了 OpenCode 和 Claude Code（Claude 不支持助手）")
        fake(bin, "opencode"); fake(bin, "claude")
        ToolFinder.clearCache(); ToolsStore.shared.tick += 1   // 和设置里装完时一样
        check("弹窗列表马上出现装好的 OpenCode，不出现不支持助手的 Claude、没装的 Kiro", AssistBackend.available == [.opencode], "\(AssistBackend.available)")
        await shotPopup(snapDir, "popup-after.png")
        check("原来选着的 Kiro 没装：自动换成装好的 OpenCode", a.backend == .opencode, a.backend.rawValue)
        AIRuntime.appsRoot = "/Applications"
        ToolFinder.setTestDirs([])
    }

    // MARK: snap

    static func snap(_ dir: String) async {
        let s = ToolsStore.shared
        HealthCache.memoryOnly = true
        s.check()
        _ = await Hub.wait(60) { !s.checking }
        s.checkHealth(force: true)
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await Hub.wait(180) { s.healthChecking.isEmpty }
        try? await Task.sleep(nanoseconds: 300_000_000)
        _ = await Hub.wait(180) { s.healthChecking.isEmpty }
        s.jobs["codex"] = InstallJob(phase: .running, command: "npm install -g @openai/codex@latest --no-fund --no-audit",
                                     output: "npm http fetch GET 200 https://registry.example/@openai%2fcodex 312ms\nadded 1 package in 3s\n")
        s.jobs["qwen"] = InstallJob(phase: .failed, command: "npm install -g @qwen-code/qwen-code@latest",
                                    output: "npm error code EACCES\nnpm error syscall mkdir\n",
                                    error: ToolsStore.reason(243, false, "EACCES", installedButMissing: false))
        let view = Form { DefaultAISection(); ExternalToolsSection() }.formStyle(.grouped).frame(width: 760, height: 1500)
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 760, height: 1500), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: view)
        win.contentView = host
        win.alphaValue = 0
        win.orderFront(nil)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let p = (dir as NSString).appendingPathComponent("settings-tools.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: p))
            print("[runtime] 截图：\(p)")
        }
        win.orderOut(nil)
    }
}
