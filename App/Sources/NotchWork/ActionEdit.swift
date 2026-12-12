import AppKit
import SwiftUI

// MARK: - 手动新建 / 编辑 / 删除动作
// 和「固化」走同一套动作卡文件（actions/<id>.json）：执行、确认、追问、完成、参数记忆、常用组合都不用另外处理。

/// 可勾选的工具：(kiro 工具名, 中文说明, 是否只读)
let actionToolChoices: [(id: String, label: String, readOnly: Bool)] = [
    ("fs_read", "读文件", true), ("grep", "搜索内容", true), ("glob", "找文件", true),
    ("web_search", "联网搜索", true), ("web_fetch", "读网页", true),
    ("execute_bash", "执行命令", false), ("fs_write", "写文件", false),
]

/// 表单里的一个参数（和动作卡里的 ActionParam 互相转换）
struct ParamDraft: Identifiable, Hashable {
    var key: String
    var label: String = ""
    /// text 文字 / multi 多值 / choice 数字选项 / folder 目录 / clipboard 剪贴板（只有原来就是剪贴板的才显示）
    var kind: String = "text"
    var defaultValue: String = ""
    /// 选项，逗号分隔
    var options: String = ""
    var required: Bool? = nil
    var id: String { key }
}

/// 表单里正在编辑的内容；纯数据，方便无界面核对
struct ActionDraft {
    var original: ActionCard? = nil
    var name = ""
    var icon = "⚡️"
    var text = ""            // 提示词（脚本动作是脚本）
    var cwd = ""
    var tools: Set<String> = ["fs_read", "grep", "glob"]
    var writes = false
    var writesNote = ""
    var params: [ParamDraft] = []
    /// 主人自己点过「会对外写东西」后，不再按字眼自动改它
    var writesTouched = false
    /// ai 交给 AI / script 直接跑脚本
    var mode = "ai"
    /// 另一种方式下写的内容（切回去还在）
    var altText = ""
    /// 主人说的那句话
    var ask = ""
    /// 判断结果那句话（「判断为：直接跑脚本……」）；空 = 没生成过
    var verdict = ""

    var isScript: Bool { mode == "script" }

    init() {}
    init(_ c: ActionCard) {
        original = c; name = c.name; icon = c.icon
        mode = c.isScript ? "script" : "ai"
        text = c.isScript ? c.script : c.prompt
        altText = c.isScript ? c.prompt : c.script
        ask = c.ask
        cwd = c.cwd; tools = Set(c.tools); writes = c.writes; writesNote = c.writesNote
        if c.isScript && tools.isEmpty { tools = ["fs_read", "grep", "glob"] }   // 切到「交给 AI」时的默认工具
        writesTouched = true
        params = c.params.map { p in
            var d = ParamDraft(key: p.key, label: p.label)
            switch p.kind {
            case "choice": d.kind = "choice"
            case "folder": d.kind = "folder"
            case "clipboard": d.kind = "clipboard"
            default: d.kind = (p.multi == true || (p.multi == nil && (p.label.contains("多个") || p.label.contains("逗号") || p.label.contains("，分隔")))) ? "multi" : "text"
            }
            d.defaultValue = p.defaultValue ?? ""
            d.options = (p.options ?? []).joined(separator: ", ")
            d.required = p.required
            return d
        }
    }

    /// 提示词（和执行目录）里的 {{参数名}}，按第一次出现的顺序
    static func placeholders(_ texts: [String]) -> [String] {
        var out: [String] = []
        guard let re = try? NSRegularExpression(pattern: "\\{\\{([^{}\\s]+)\\}\\}") else { return out }
        for t in texts {
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let k = ns.substring(with: m.range(at: 1))
                if !out.contains(k) { out.append(k) }
            }
        }
        return out
    }

    /// 脚本里的 $P_参数名 / ${P_参数名}，按第一次出现的顺序
    static func scriptVars(_ t: String) -> [String] {
        var out: [String] = []
        guard let re = try? NSRegularExpression(pattern: "\\$\\{?P_([A-Za-z0-9_]+)") else { return out }
        let ns = t as NSString
        for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let k = ns.substring(with: m.range(at: 1))
            if !out.contains(k) { out.append(k) }
        }
        return out
    }

    /// 同步参数：AI 方式按提示词里的 {{}}，脚本方式按命令里的 $P_xxx（执行目录里的 {{}} 两种都算）。
    /// 还在的保留主人填的内容，新出现的加上，不见了的去掉
    mutating func syncParams() {
        var keys = isScript ? Self.scriptVars(text) : Self.placeholders([text])
        for k in Self.placeholders([cwd]) where !keys.contains(k) { keys.append(k) }
        params = keys.map { k in params.first(where: { $0.key == k }) ?? ParamDraft(key: k, label: "") }
    }

    static let writeWords = ["推送", "提交", "发消息", "发送", "提缺陷", "录缺陷", "改状态", "流转", "合并", "发布", "评论", "删除", "删掉", "push", "commit"]
    /// 提示词或命令里出现的、像是要对外写东西（或删东西）的字眼
    var writeHits: [String] {
        let low = text.lowercased()
        var hits = Self.writeWords.filter { low.contains($0) }
        if low.contains("git push") { hits.removeAll { $0 == "push" }; hits.insert("git push", at: 0) }
        if low.range(of: "(^|[\\s;&|(])rm\\s", options: .regularExpression) != nil { hits.append("rm") }
        return hits
    }

    /// 切换「交给 AI / 直接跑脚本」：两边写的内容各自保留
    mutating func switchMode(_ m: String) {
        guard m != mode else { return }
        swap(&text, &altText)
        mode = m
        if text.isEmpty && m == "ai" { text = ask }
        syncParams()
    }

    /// 用生成结果填表单；编辑时沿用原来的动作卡（id、执行历史不变）
    mutating func apply(_ g: ActionGenResult) {
        mode = g.mode; name = g.name; icon = g.icon; text = g.text; altText = ""
        if !g.cwd.isEmpty { cwd = g.cwd }
        tools = Set(g.mode == "script" ? ["fs_read", "grep", "glob"] : g.tools)
        params = g.params
        syncParams()
        for g0 in g.params { if let i = params.firstIndex(where: { $0.key == g0.key }) { params[i] = g0 } }
        verdict = g.verdict
        writesTouched = false; writes = g.writes
        autoWrites()
    }

    /// 没手动点过的话，按字眼自动勾上；返回是否刚被自动勾上
    @discardableResult
    mutating func autoWrites() -> Bool {
        guard !writesTouched, !writes, !writeHits.isEmpty else { return false }
        writes = true; return true
    }

    var problem: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "名称还没填" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return isScript ? "命令还没填" : "提示词还没填" }
        return nil
    }

    /// 生成动作卡；id 由调用方决定（新建时用名称生成，编辑时沿用）
    func card(id: String) -> ActionCard {
        var c = original ?? ActionCard(id: id, name: name)
        c.id = id
        c.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.icon = icon.trimmingCharacters(in: .whitespaces).isEmpty ? "⚡️" : icon.trimmingCharacters(in: .whitespaces)
        c.mode = mode
        if isScript { c.script = text; c.prompt = altText } else { c.prompt = text; c.script = altText }
        c.ask = ask.trimmingCharacters(in: .whitespacesAndNewlines)
        c.cwd = cwd.trimmingCharacters(in: .whitespaces)
        let order = actionToolChoices.map { $0.id }
        // 保留卡里原来有、但表单里没有的工具名，免得编辑时悄悄丢掉
        c.tools = isScript ? [] : tools.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }
        c.writes = writes
        c.writesNote = writes ? writesNote : ""
        c.params = Self.toParams(params)
        if original == nil { c.source = "manual"; c.createdAt = nowString() }
        return c
    }

    /// 表单里的参数 → 动作卡里的参数
    static func toParams(_ ds: [ParamDraft]) -> [ActionParam] {
        ds.map { d in
            let opts = d.options.split(whereSeparator: { ",，\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var p = ActionParam(key: d.key, label: d.label.trimmingCharacters(in: .whitespaces).isEmpty ? d.key : d.label.trimmingCharacters(in: .whitespaces),
                                kind: d.kind == "multi" ? "text" : d.kind, required: d.required)
            if d.kind == "choice" { p.options = opts }
            p.multi = d.kind == "multi" ? true : (d.kind == "text" ? false : nil)
            let dv = d.defaultValue.trimmingCharacters(in: .whitespaces)
            if !dv.isEmpty && (d.kind != "choice" || opts.contains(dv)) && d.kind != "clipboard" { p.defaultValue = dv }
            return p
        }
    }
}

// MARK: - 存储：保存 / 删除

extension ActionStore {
    private var deletedDir: String { (stateDir as NSString).appendingPathComponent("deleted") }

    /// 新建：id 由名称生成，不和已有的重名
    @discardableResult
    func create(_ d: ActionDraft) -> ActionCard {
        let c = d.card(id: uniqueId(d.name))
        save(c)
        return c
    }

    /// 编辑：沿用原来的 id，执行历史和参数记录都还接得上
    func update(_ d: ActionDraft) {
        guard let o = d.original else { return }
        save(d.card(id: o.id))
    }

    /// 删除：动作卡文件删掉；这个动作的执行历史、参数记录改名成 .bak 放进 actions/.state/deleted/。返回出错原因
    func deleteCard(_ c: ActionCard) -> String? {
        if runs.contains(where: { $0.cardId == c.id && $0.isRunning }) { return "这个动作正在执行，先停止再删" }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: deletedDir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        func bak(_ suffix: String) -> String { (deletedDir as NSString).appendingPathComponent("\(c.id)-\(stamp).\(suffix).bak") }
        // 执行历史：历史文件是所有动作共用的，只把这个动作的几条拿出来另存
        let mine = runs.filter { $0.cardId == c.id }
        if !mine.isEmpty {
            let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let d = try? e.encode(mine) { try? d.write(to: URL(fileURLWithPath: bak("history.json"))) }
            runs.removeAll { $0.cardId == c.id }
            saveHistory()
        }
        // 参数记录
        let pf = (stateDir as NSString).appendingPathComponent("params/\(c.id).json")
        if fm.fileExists(atPath: pf) { try? fm.moveItem(atPath: pf, toPath: bak("params.json")) }
        memCache[c.id] = nil
        improvements.removeAll { $0.cardId == c.id }
        paramSuggestions.removeAll { $0.cardId == c.id }
        saveCandidates()
        delete(c)
        memoryTick += 1
        return nil
    }
}

// MARK: - 表单

struct ActionEditView: View {
    /// nil = 新建
    var cardId: String?
    @ObservedObject var model: NotchModel
    @ObservedObject var store: ActionStore
    @State private var d = ActionDraft()
    @State private var loaded = false
    @State private var warn = ""
    @State private var autoHint = ""
    @State private var confirmDelete = false
    @State private var deleteError = ""
    /// 新建时先「说一句你想做什么」；点「跳过，自己填」或生成后进表单
    @State private var asking = true
    @State private var generating = false
    @State private var genStart = Date()
    @State private var genPhase = GenPhase.rule
    /// 直接跑脚本、命令框空着时自动写脚本
    @State private var scriptBusy = false
    @State private var scriptNote = ""
    @State private var scriptFailed = false
    @State private var scriptStart = Date()
    @State private var scriptPhase = GenPhase.history

    static let emojis = ["⚡️", "🔍", "📝", "🚀", "📤", "🧹", "📊", "🐛", "📂", "✅", "🔧", "📅"]

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    var card: ActionCard? { cardId.flatMap { id in store.cards.first { $0.id == id } } }

    var body: some View {
        if cardId != nil && card == nil {
            ActionSheet(model: model, title: "动作不在了", icon: "⚠️") { Text("这个动作卡已经被删掉了").font(.system(size: FS.body)).foregroundStyle(.secondary) }
        } else {
            ActionSheet(model: model, title: cardId == nil ? "新建动作" : "编辑动作", icon: d.icon) {
                if confirmDelete, let c = card { deleteConfirm(c) }
                else if cardId == nil && asking { askStep }
                else { form }
            }
            .onAppear {
                if !loaded {
                    if let c = card { d = ActionDraft(c) }
                    if let a = initialAsk, d.ask.isEmpty { d.ask = a }
                    if let p = preset { d = p; asking = false; autoHint = d.writes && !d.writesTouched ? (d.writeHits.isEmpty ? "Kiro 判断这个动作会对外写或删东西，已默认勾上「每次先确认」。不对可以取消勾选。" : writesHint) : "" }
                    loaded = true
                    if preset != nil && !noAutoScript { autoScriptIfEmpty() }
                }
            }
        }
    }

    /// 调试截图用：一打开就带着这句描述
    var initialAsk: String? = nil
    /// 调试截图用：直接显示生成后的表单
    var preset: ActionDraft? = nil
    /// 调试截图用：命令框空着也不自动写脚本（截「生成中」以外的样子）
    var noAutoScript = false

    // MARK: 第一步：说一句你想做什么

    static let askExamples = ["帮我执行 ~/bin/deploy.sh，参数是环境名", "每天看一下 demo-web 有没有没推送的提交", "跑 python3 ~/tools/clean.py --days 7"]

    var askStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            lbl("说一句你想做什么")
            Text("应用会判断怎么执行：固定的脚本或命令直接跑，不经过 AI；你以前在 AI 对话里反复让 AI 跑的同一个脚本，也会从历史里找出来直接跑；没跑过的，先让 Kiro 写成脚本；只有每次要看情况判断的才交给 AI。选了直接跑脚本，命令由它自动写好，不用你自己输。生成后名称、图标、参数都可以改。")
                .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $d.ask).font(.system(size: FS.body)).scrollContentBackground(.hidden)
                    .padding(6).frame(minHeight: 150).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
                if d.ask.isEmpty {
                    Text("例如：" + Self.askExamples[0]).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.38))
                        .padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                }
            }
            lbl("例子（点一下填进去）")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.askExamples, id: \.self) { e in
                    Button { d.ask = e } label: {
                        Text(e).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.75)).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Color(white: 0.13), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            if generating { generatingNote }
            if !warn.isEmpty { Text(warn).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
            Spacer()
            HStack {
                actionPill("跳过，自己填") { warn = ""; asking = false }
                Spacer()
                actionPill("取消") { close() }
                actionPill(generating ? "生成中…" : "生成动作", true) { generate() }
            }
        }
    }

    var generatingNote: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let sec = Int(ctx.date.timeIntervalSince(genStart))
            let t: String = {
                switch genPhase {
                case .rule: return "正在判断…"
                case .history: return "规则判断不了，正在查历史对话…（只读，看 AI 以前有没有反复帮你跑过同一个命令）已等 \(sec) 秒"
                case .kiro: return "历史里没找到，正在让 Kiro 写脚本…（它只读看看相关目录，判断能不能写成固定脚本，写不了才交给 AI；不跑命令、不改东西）已等 \(sec) 秒，最多 3 分钟"
                }
            }()
            Text(t).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.45))
        }
    }

    func generate() {
        let a = d.ask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { warn = "先说一句你想做什么，或点「跳过，自己填」"; return }
        guard !generating else { return }
        warn = ""; generating = true; genStart = Date(); genPhase = .rule; scriptNote = ""
        Task { @MainActor in
            let g = await ActionGen.generate(a, phase: { p in await MainActor.run { genPhase = p } })
            let keepCwd = d.cwd
            d.apply(g)
            if !keepCwd.isEmpty && g.cwd.isEmpty { d.cwd = keepCwd; d.syncParams() }
            autoHint = d.writes ? (d.writeHits.isEmpty ? "Kiro 判断这个动作会对外写或删东西，已默认勾上「每次先确认」。不对可以取消勾选。" : writesHint) : ""
            generating = false; asking = false
            scriptNote = ""; scriptFailed = false
            autoScriptIfEmpty()
        }
    }

    /// 进了「直接跑脚本」、命令框还空着：自动写脚本，不让主人自己输命令
    func autoScriptIfEmpty() {
        guard d.isScript, d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !scriptBusy, !scriptFailed else { return }
        makeScript()
    }

    /// 先查历史对话里 AI 反复跑过的命令，没有就让 Kiro（只读）写；失败才提示原因，可以重试
    func makeScript() {
        let a = d.ask.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = a.isEmpty ? d.name.trimmingCharacters(in: .whitespacesAndNewlines) : a
        guard !q.isEmpty else { scriptFailed = true; scriptNote = "先在上面的描述或名称里写一句要做什么，再点「生成脚本」"; return }
        guard !scriptBusy else { return }
        scriptBusy = true; scriptFailed = false; scriptNote = ""; scriptStart = Date(); scriptPhase = .history
        Task { @MainActor in
            let r = await ActionGen.writeScript(q, phase: { p in await MainActor.run { scriptPhase = p } })
            scriptBusy = false
            switch r {
            case .failure(let e):
                scriptFailed = true
                scriptNote = "没生成出脚本：\(e.message)。可以点「重新生成脚本」再试，或切到「交给 AI」。"
            case .success(let g):
                guard d.isScript else { return }
                d.text = g.text
                if !g.cwd.isEmpty { d.cwd = g.cwd }
                d.syncParams()
                for p in g.params { if let i = d.params.firstIndex(where: { $0.key == p.key }) { d.params[i] = p } }
                if d.name.trimmingCharacters(in: .whitespaces).isEmpty { d.name = g.name }
                if g.writes && !d.writesTouched { d.writes = true }
                textChanged()
                scriptNote = "已生成脚本：" + g.verdict.replacingOccurrences(of: "判断为：直接跑脚本，不经过 AI", with: "")
            }
        }
    }

    @ViewBuilder
    var scriptFinder: some View {
        if d.isScript {
            if scriptBusy {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let sec = Int(ctx.date.timeIntervalSince(scriptStart))
                    Text(scriptPhase == .history ? "正在生成脚本…先查历史对话里 AI 有没有反复跑过（只读），已等 \(sec) 秒"
                         : "正在生成脚本…历史里没找到，Kiro 正在只读看看相关目录写脚本（不跑命令、不改东西），已等 \(sec) 秒，最多 3 分钟")
                        .font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.45)).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    actionPill(d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "生成脚本" : "重新生成脚本") { scriptFailed = false; makeScript() }
                    Text("按描述自动写，会覆盖下面的命令").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
                    Spacer()
                }
            }
            if !scriptNote.isEmpty {
                Text(scriptNote).font(.system(size: FS.small))
                    .foregroundStyle(scriptFailed ? Color(red: 1, green: 0.6, blue: 0.6) : Color(red: 0.55, green: 0.85, blue: 0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var writesHint: String {
        "\(d.isScript ? "命令" : "提示词")里出现了「\(d.writeHits.prefix(3).joined(separator: "、"))」，已默认勾上「每次先确认」。不对可以取消勾选。"
    }

    // MARK: 方式：判断结果 + 切换

    var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("执行方式").font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6))
                modeSwitch(d.mode) { m in d.switchMode(m); textChanged(); autoScriptIfEmpty() }
                Spacer()
            }
            let line = d.verdict.isEmpty ? (cardId == nil ? "自己填：选好方式再写内容" : "当前方式：" + (d.isScript ? "直接跑脚本，不经过 AI" : "交给 AI")) : d.verdict
            Text(line + (d.verdict.isEmpty || d.mode == generatedMode ? "" : "；你已改成「\(d.isScript ? "直接跑脚本" : "交给 AI")」"))
                .font(.system(size: FS.small)).foregroundStyle(d.isScript ? Color(red: 0.55, green: 0.85, blue: 0.65) : Color(red: 0.78, green: 0.72, blue: 1))
                .fixedSize(horizontal: false, vertical: true)
            if cardId != nil || !d.ask.isEmpty {
                lbl("描述（改了可以重新生成，会覆盖下面的内容）")
                HStack(alignment: .top, spacing: 6) {
                    inputBox(TextField("说一句你想做什么", text: $d.ask, axis: .vertical).textFieldStyle(.plain).font(.system(size: FS.body)).lineLimit(1...3))
                    actionPill(generating ? "生成中…" : "重新生成") { generate() }
                }
                if generating { generatingNote }
            }
        }
        .padding(10).background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 8))
    }

    var generatedMode: String { d.verdict.contains("直接跑脚本") ? "script" : "ai" }

    func lbl(_ t: String) -> some View { Text(t).font(.system(size: FS.small, weight: .semibold)).foregroundStyle(Color(white: 0.6)) }

    var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    modeSection
                    lbl("名称（必填）")
                    inputBox(TextField("动作名称，如：查未合并改动", text: $d.name).textFieldStyle(.plain).font(.system(size: FS.body)))
                    lbl("图标（点选，或自己输入一个表情）")
                    HStack(spacing: 6) {
                        FlowLayout(spacing: 6) {
                            ForEach(Self.emojis, id: \.self) { e in
                                Button { d.icon = e } label: {
                                    Text(e).font(.system(size: FS.title)).frame(width: 34, height: 30)
                                        .background(d.icon == e ? actPurple.opacity(0.45) : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
                                }.buttonStyle(.plain)
                            }
                        }
                        inputBox(TextField("自己输入", text: $d.icon).textFieldStyle(.plain).font(.system(size: FS.body))).frame(width: 90)
                    }
                    lbl(d.isScript ? "命令（必填）：zsh 直接执行，不经过 AI；参数用 \"$P_参数名\" 引用，最长跑 10 分钟" : "提示词（必填）：{{参数名}} 标出每次会变的地方")
                    scriptFinder
                    TextEditor(text: $d.text).font(.system(size: FS.body)).scrollContentBackground(.hidden)
                        .padding(6).frame(minHeight: 130).background(Color(white: 0.15), in: RoundedRectangle(cornerRadius: 7))
                        .onChange(of: d.text) { _ in textChanged() }
                    paramsSection
                    lbl("执行目录（可选，空 = 家目录；可以写 {{参数名}} 配合「目录」参数）")
                    HStack(spacing: 6) {
                        inputBox(TextField("如 ~/Work/项目", text: $d.cwd).textFieldStyle(.plain).font(.system(size: FS.body)))
                        actionPill("选择…") {
                            let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.allowsMultipleSelection = false
                            if o.runModal() == .OK, let u = o.url { d.cwd = u.path }
                        }
                    }
                    .onChange(of: d.cwd) { _ in d.syncParams() }
                    if !d.isScript { toolsSection }
                    writesSection
                }.padding(.trailing, 2)
            }
            if !warn.isEmpty { Text(warn).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
            HStack {
                if cardId != nil {
                    actionPill("删除动作") { deleteError = ""; confirmDelete = true }
                }
                Spacer()
                actionPill("取消") { close() }
                actionPill(cardId == nil ? "创建动作" : "保存", true) { save() }
            }
        }
    }

    func textChanged() {
        d.syncParams()
        if d.autoWrites() { autoHint = writesHint }
        else if d.writeHits.isEmpty && !d.writesTouched { autoHint = "" }
    }

    func save() {
        if let p = d.problem { warn = p; return }
        warn = ""
        if cardId == nil { store.create(d) } else { store.update(d) }
        close()
    }

    // 参数：按提示词里的 {{}} 自动列出
    @ViewBuilder
    var paramsSection: some View {
        lbl(d.isScript ? "参数（按命令里的 $P_xxx 自动列出）" : "参数（按提示词里的 {{}} 自动列出）")
        if d.params.isEmpty {
            Text(d.isScript ? "命令里还没有 $P_参数名，所以点按钮时不用填任何东西。" : "提示词里还没有 {{参数名}}，所以点按钮时不用填任何东西。").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45))
        }
        ForEach($d.params) { $p in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Badge(text: d.isScript ? "$P_" + p.key : "{{" + p.key + "}}", fg: actPurple, bg: actPurple.opacity(0.18), fs: FS.small)
                    inputBox(TextField("说明（表单上显示的标签）", text: $p.label).textFieldStyle(.plain).font(.system(size: FS.body)))
                }
                HStack(spacing: 6) {
                    ForEach(kindChoices(p.kind), id: \.0) { k, t in
                        Button { p.kind = k } label: {
                            Text(t).font(.system(size: FS.small)).padding(.horizontal, 10).padding(.vertical, 4)
                                .foregroundStyle(p.kind == k ? Color.black : Color(white: 0.7))
                                .background(p.kind == k ? Color.white : Color(white: 0.15), in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                if p.kind == "choice" {
                    inputBox(TextField("选项，逗号分隔，如 1, 2, 3, 7", text: $p.options).textFieldStyle(.plain).font(.system(size: FS.body)))
                }
                if p.kind != "clipboard" {
                    inputBox(TextField(p.kind == "choice" ? "默认选哪个（可空）" : "默认值（可空）", text: $p.defaultValue).textFieldStyle(.plain).font(.system(size: FS.body)))
                }
            }
            .padding(8).background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    func kindChoices(_ cur: String) -> [(String, String)] {
        var a = [("text", "文字"), ("multi", "多值"), ("choice", "数字选项"), ("folder", "目录")]
        if cur == "clipboard" { a.append(("clipboard", "剪贴板")) }
        return a
    }

    var toolsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            lbl("允许 AI 用的工具（默认只勾只读的）")
            FlowLayout(spacing: 8) {
                ForEach(actionToolChoices, id: \.id) { t in
                    Toggle(isOn: Binding(get: { d.tools.contains(t.id) }, set: { if $0 { d.tools.insert(t.id) } else { d.tools.remove(t.id) } })) {
                        Text(t.label + (t.readOnly ? "" : "（会改东西）")).font(.system(size: FS.small))
                    }.toggleStyle(.checkbox)
                }
            }
            let extra = d.tools.filter { x in !actionToolChoices.contains { $0.id == x } }.sorted()
            if !extra.isEmpty { Text("卡里还有这些工具，保存时会保留：" + extra.joined(separator: "、")).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.45)) }
        }
    }

    var writesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { d.writes }, set: { d.writes = $0; d.writesTouched = true; if !$0 { autoHint = "" } })) {
                Text("会对外写东西（推送、提交、发消息、提缺陷、改状态）→ 每次先确认").font(.system(size: FS.body))
            }.toggleStyle(.checkbox)
            if !autoHint.isEmpty { Text(autoHint).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.45)).fixedSize(horizontal: false, vertical: true) }
            else if !d.writes && !d.writeHits.isEmpty && d.writesTouched {
                Text("\(d.isScript ? "命令" : "提示词")里有「\(d.writeHits.prefix(3).joined(separator: "、"))」，如果真会对外写，建议勾上。").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
            }
            if d.writes {
                inputBox(TextField("对外写了什么（确认页上显示，可空）", text: $d.writesNote).textFieldStyle(.plain).font(.system(size: FS.body)))
            }
        }
    }

    func deleteConfirm(_ c: ActionCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("确定删除「\(c.name)」？").font(.system(size: FS.body, weight: .semibold))
            Text("动作卡会被删掉，面板上不再有这个按钮。它的执行历史和参数记录不会丢：改名成 .bak，放在 actions/.state/deleted/ 里，需要时可以手动改回来。")
                .font(.system(size: FS.body)).foregroundStyle(Color(white: 0.8)).fixedSize(horizontal: false, vertical: true)
            if !deleteError.isEmpty { Text(deleteError).font(.system(size: FS.small)).foregroundStyle(Color(red: 1, green: 0.6, blue: 0.6)) }
            Spacer()
            HStack {
                Spacer()
                actionPill("先不删") { confirmDelete = false }
                actionPill("确认删除", true) {
                    if let e = store.deleteCard(c) { deleteError = e } else { close() }
                }
            }
        }
    }
}

/// 「交给 AI / 直接跑脚本」切换：新建、编辑、固化三个表单共用
func modeSwitch(_ cur: String, _ set: @escaping (String) -> Void) -> some View {
    HStack(spacing: 4) {
        ForEach([("ai", "交给 AI"), ("script", "直接跑脚本")], id: \.0) { m, t in
            Button { set(m) } label: {
                Text(t).font(.system(size: FS.small, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 5)
                    .foregroundStyle(cur == m ? Color.black : Color(white: 0.7))
                    .background(cur == m ? Color.white : Color(white: 0.17), in: Capsule())
            }.buttonStyle(.plain)
        }
    }
}
