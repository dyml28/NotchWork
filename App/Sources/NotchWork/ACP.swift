import Foundation

// MARK: - ACP 客户端：和 kiro-cli acp / lingee-cli acp 对话（JSON-RPC 2.0，一行一帧，走标准输入输出）
// 各底层走同一套代码，只有启动命令和「系统提示怎么给」不一样（见 AssistBackend）。
// 实测（2026-12）：
//   Kiro 3.10：跑任何 shell 命令前都会发 session/request_permission（带 rawInput.command），选项有 allow_once / allow_always / reject_once；
//              session/new 不收系统提示，只能放在第一句话前面；另有一堆 _kiro.dev/ 开头的通知，忽略即可。
//   灵基 0.2.5：命令默认在沙盒里跑（只能写工作目录），沙盒内的命令不问授权；要出沙盒（写工作目录外的文件等）才发授权请求，
//              请求里没有命令原文，要按 toolCallId 去对之前的 tool_call；选项只有 allow_once / reject_once。
//              session/new 收 systemPrompt：{"mode":"append","content":[{"type":"text","text":"…"}]}。
// 换模型（2026-12 实测）：模型列表都从 session/new 的回应里取，不写死——
//   Kiro 3.11：回 models {currentModelId, availableModels[{modelId,name,description}]}，用 session/set_model {sessionId, modelId} 切；
//              切成不存在的模型时 set_model 也回成功，下一句话才报「The model 'x' is not available」。
//   灵基 0.2.5：回 configOptions 里 category 是 model 的那项 {id, currentValue, options[{value,name}]}，用 session/set_config_option {sessionId, configId, value} 切。
//   两种都认，以后接进来的 ACP 工具只要按标准给了其中一种，就能选模型。

/// 「助手」页签能切换的底层：原生支持 ACP 的运行环境（Kiro、灵基 lingee-cli，都实测过，授权请求按 ACP 标准格式处理），
/// 外加灵基 Build（走本机 linky 的 build 命令组，一轮一次对话，见 Build.swift）。不支持 ACP 的命令行 AI 只用于一次性问答。
enum AssistBackend: String, CaseIterable, Codable, Sendable {
    case kiro, lingee, build
    /// 对应的命令行 AI；Build 不是命令行 AI，为 nil
    var runtime: AIRuntime? { AIRuntime(rawValue: rawValue) }
    /// 走 ACP 连接的（Build 不走）
    var isACP: Bool { runtime?.acpArgs != nil }
    var label: String { self == .build ? "灵基 Build" : runtime?.label ?? rawValue }
    /// 页签上的短名字
    var shortLabel: String {
        switch self { case .kiro: "Kiro"; case .lingee: "灵基"; case .build: "Build" }
    }
    var installed: Bool { self == .build ? BuildRuntime.on : runtime?.installed ?? false }
    /// 检测出用不了（没登录等；没检测过的先算能用）
    var unusable: Bool { self == .build ? BuildRuntime.unusable : runtime.map { HealthCache.unusable($0) } ?? true }
    /// 装了但在设置里关掉了
    var switchedOff: Bool { self == .build ? BuildRuntime.switchedOff : runtime?.switchedOff ?? false }
    /// 设置 → 外部工具里那一行
    var toolId: String { self == .build ? BuildRuntime.toolId : runtime?.toolId ?? rawValue }

    /// 启动命令；找不到就返回 nil。灵基找不到 lingee-cli 时用灵基客户端自带的程序（它的 acp 不带参数）
    var command: (exe: String, args: [String], fallback: Bool)? {
        guard let rt = runtime, let r = rt.resolve(), let a = rt.acpArgs else { return nil }
        return (r.exe, r.fallback ? ["acp"] : a, r.fallback)
    }

    /// 本机装了、而且能用的（检测出没登录、模型不可用、账号停用的不算；没检测过的先算能用）。第一个就是默认
    static var available: [AssistBackend] { allCases.filter { $0.installed && !$0.unusable } }
    /// 能开 ACP 会话的（工作项判断这类要接着一个会话跑的只用这些）
    static var acpAvailable: [AssistBackend] { available.filter(\.isACP) }

    static var env: [String: String] { ActionProc.env() }
}

struct ACPError: Error, LocalizedError { var message: String; var errorDescription: String? { message } }

/// 底层发来的授权请求
struct ACPPermission: Sendable {
    var sessionId: String
    var toolCallId: String
    var title: String
    var command: String
    var reason: String
    var options: [(id: String, kind: String)]
}

final class ACPConn: @unchecked Sendable {
    let backend: AssistBackend
    private let proc = Process()
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private let lock = NSLock()
    private var nextId = 0
    private var waiters: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var buf = Data()
    private var errTail = ""
    private(set) var alive = false
    /// 系统提示能不能放进 session/new（只有 lingee-cli 支持；其余放在第一句话前面）
    private(set) var systemPromptInSession = false
    private var closable = false

    /// 会话里的进展（文字片段、工具调用……），在主线程上回调
    var onUpdate: @MainActor (_ session: String, _ update: [String: Any]) -> Void = { _, _ in }
    /// 授权请求：返回选中的 optionId，nil = 取消
    var onPermission: @MainActor (_ req: ACPPermission) async -> String? = { _ in nil }
    var onExit: @MainActor (_ why: String) -> Void = { _ in }

    init(_ b: AssistBackend) { backend = b }

    func start(cwd: String) throws {
        guard let c = backend.command else { throw ACPError(message: backend.switchedOff ? ToolSwitch.offMsg(backend.label) + "，或在上面换一个" : "本机没找到 \(backend.runtime?.cli ?? backend.label)：到「设置 → 外部工具」安装，或在上面换一个") }
        systemPromptInSession = backend == .lingee && !c.fallback
        closable = backend == .lingee && !c.fallback
        proc.executableURL = URL(fileURLWithPath: c.exe)
        proc.arguments = c.args
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        proc.environment = backend.runtime?.launchEnvironment(c.exe, fallback: c.fallback) ?? ActionProc.env(forExe: c.exe)
        proc.standardInput = inPipe; proc.standardOutput = outPipe; proc.standardError = errPipe
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.feed(d)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.lock(); self.errTail = String((self.errTail + String(decoding: d, as: UTF8.self)).suffix(600)); self.lock.unlock()
        }
        proc.terminationHandler = { [weak self] p in
            guard let self else { return }
            self.lock.lock()
            self.alive = false
            let ws = self.waiters; self.waiters = [:]
            let tail = self.errTail.trimmingCharacters(in: .whitespacesAndNewlines)
            self.lock.unlock()
            let why = "\(self.backend.label) 的进程退出了（\(p.terminationStatus)）" + (tail.isEmpty ? "" : "：" + String(tail.suffix(200)))
            for (_, w) in ws { w.resume(throwing: ACPError(message: why)) }
            Task { @MainActor in self.onExit(why) }
        }
        try proc.run()
        alive = true
    }

    func stop() {
        guard proc.isRunning else { return }
        try? inPipe.fileHandleForWriting.close()
        let p = proc
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
    }

    // MARK: 收发

    private func write(_ o: [String: Any]) {
        guard alive, var d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return }
        d.append(10)
        try? inPipe.fileHandleForWriting.write(contentsOf: d)
    }

    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval = 120) async throws -> [String: Any] {
        guard alive else { throw ACPError(message: "\(backend.label) 没在运行") }
        let id: Int = { lock.lock(); defer { lock.unlock() }; nextId += 1; return nextId }()
        let box = ACPParams(params)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: Any], Error>) in
            lock.lock(); waiters[id] = c; lock.unlock()
            write(["jsonrpc": "2.0", "id": id, "method": method, "params": box.v])
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock(); let w = self.waiters.removeValue(forKey: id); self.lock.unlock()
                w?.resume(throwing: ACPError(message: "\(self.backend.label) 超过 \(Int(timeout)) 秒没回应"))
            }
        }
    }

    func notify(_ method: String, _ params: [String: Any]) { write(["jsonrpc": "2.0", "method": method, "params": params]) }

    private func respond(_ id: Any, result: [String: Any]? = nil, error: String? = nil) {
        var o: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let e = error { o["error"] = ["code": -32601, "message": e] } else { o["result"] = result ?? [:] }
        write(o)
    }

    private func feed(_ d: Data) {
        lock.lock()
        buf.append(d)
        var lines: [Data] = []
        while let nl = buf.firstIndex(of: 10) {
            lines.append(buf[buf.startIndex..<nl])
            buf = Data(buf[buf.index(after: nl)...])
        }
        lock.unlock()
        for l in lines where !l.isEmpty {
            guard let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any] else { continue }
            handle(o)
        }
    }

    private func handle(_ o: [String: Any]) {
        let method = o["method"] as? String
        if let method, let id = o["id"] {
            // 底层问我们的请求
            if method == "session/request_permission" {
                let p = (o["params"] as? [String: Any]) ?? [:]
                let tc = (p["toolCall"] as? [String: Any]) ?? [:]
                let raw = (tc["rawInput"] as? [String: Any]) ?? [:]
                let meta = (tc["_meta"] as? [String: Any]) ?? [:]
                let pres = (raw["presentation"] as? [String: Any]) ?? [:]
                let req = ACPPermission(
                    sessionId: (p["sessionId"] as? String) ?? "",
                    toolCallId: (tc["toolCallId"] as? String) ?? "",
                    title: (pres["title"] as? String) ?? (tc["title"] as? String) ?? "",
                    command: (raw["command"] as? String) ?? "",
                    reason: (pres["description"] as? String) ?? (meta["description"] as? String) ?? "",
                    options: ((p["options"] as? [[String: Any]]) ?? []).map { (($0["optionId"] as? String) ?? "", ($0["kind"] as? String) ?? "") })
                let idBox = ACPParams(["id": id])
                Task { @MainActor in
                    let pick = await self.onPermission(req)
                    if let pick { self.respond(idBox.v["id"]!, result: ["outcome": ["outcome": "selected", "optionId": pick]]) }
                    else { self.respond(idBox.v["id"]!, result: ["outcome": ["outcome": "cancelled"]]) }
                }
            } else {
                respond(id, error: "桌宠不支持 \(method)")
            }
            return
        }
        if let method {
            if method == "session/update", let p = o["params"] as? [String: Any],
               let sid = p["sessionId"] as? String, let u = p["update"] as? [String: Any] {
                let box = ACPParams(u)
                // 用主队列保证先后顺序：进展一定在「这一轮结束」之前处理完
                DispatchQueue.main.async { MainActor.assumeIsolated { self.onUpdate(sid, box.v) } }
            }
            return
        }
        // 回应
        guard let id = (o["id"] as? NSNumber)?.intValue else { return }
        lock.lock(); let w = waiters.removeValue(forKey: id); lock.unlock()
        let box = ACPParams(o)
        let label = backend.label
        DispatchQueue.main.async {
            if let e = box.v["error"] as? [String: Any] {
                // 具体原因（比如「模型 xx 用不了」）常放在 data 里，message 只写 Internal error
                let msg = (e["message"] as? String) ?? "\(label) 返回错误"
                let data = (e["data"] as? String) ?? ((e["data"] as? [String: Any])?["message"] as? String) ?? ""
                w?.resume(throwing: ACPError(message: data.isEmpty ? msg : (msg == "Internal error" ? data : msg + "：" + data)))
            } else {
                w?.resume(returning: (box.v["result"] as? [String: Any]) ?? [:])
            }
        }
    }

    // MARK: 常用调用

    func initialize() async throws {
        _ = try await request("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "notchwork", "title": appName, "version": "0.3"],
        ], timeout: 60)
    }

    func newSession(cwd: String, system: String?) async throws -> String {
        var p: [String: Any] = ["cwd": cwd, "mcpServers": [Any]()]
        if let system, systemPromptInSession {
            p["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": system]]]
        }
        let r = try await request("session/new", p, timeout: 120)
        guard let sid = r["sessionId"] as? String else { throw ACPError(message: "\(backend.label) 没给会话编号") }
        let ms = ACPModels.parse(r)
        if let ms { lock.lock(); sessionModels[sid] = ms; lock.unlock() }
        // 工具自己给的模型列表记下来，界面上选模型用（不写死）
        if let ms { let b = backend; Task { @MainActor in ModelCatalog.store(b, ms) } }
        return sid
    }

    /// 每个会话开的时候工具给的模型信息（列表、怎么切、它自己的默认）
    private var sessionModels: [String: ACPModels] = [:]
    func models(_ sid: String) -> ACPModels? { lock.lock(); defer { lock.unlock() }; return sessionModels[sid] }

    /// 给会话换模型。model 为 nil = 回到这个工具自己的默认。返回实际用的模型（nil = 工具没给模型信息，没法切）
    /// 列表里没有、又不是手填能认的：工具会在切或下一句话时报错，原样交回
    @discardableResult
    func setModel(_ sid: String, _ model: String?) async throws -> String? {
        guard let ms = models(sid) else {
            if model == nil { return nil }
            throw ACPError(message: "\(backend.label) 没告诉桌宠怎么换模型，这次用了它自己的默认模型")
        }
        let want = model ?? ms.defaultId
        if want == ms.current { return want }
        switch ms.via {
        case .setModel:
            _ = try await request("session/set_model", ["sessionId": sid, "modelId": want], timeout: 30)
        case .config(let cid):
            _ = try await request("session/set_config_option", ["sessionId": sid, "configId": cid, "value": want], timeout: 30)
        }
        lock.lock(); sessionModels[sid]?.current = want; lock.unlock()
        return want
    }

    /// 发一句话，等这一轮结束；返回结束原因（end_turn / cancelled …）
    func prompt(_ sid: String, _ text: String, timeout: TimeInterval) async throws -> String {
        let r = try await request("session/prompt", ["sessionId": sid, "prompt": [["type": "text", "text": text]]], timeout: timeout)
        return (r["stopReason"] as? String) ?? ""
    }

    func cancel(_ sid: String) { notify("session/cancel", ["sessionId": sid]) }

    /// 用完的会话关掉（lingee-cli 支持；别的不支持就算了）
    func close(_ sid: String) {
        lock.lock(); sessionModels[sid] = nil; lock.unlock()
        guard closable else { return }
        Task { _ = try? await self.request("session/close", ["sessionId": sid], timeout: 10) }
    }
}

final class ACPParams: @unchecked Sendable { let v: [String: Any]; init(_ v: [String: Any]) { self.v = v } }
