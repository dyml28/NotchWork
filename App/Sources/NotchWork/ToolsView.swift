import AppKit
import SwiftUI

// MARK: - 设置页：默认 AI、外部工具（启用开关、一键安装/更新、登记规则）

/// 默认 AI：一键动作、生成动作、找可固化流程、每晚整合、主题卡片都用它。只列开着的外部工具
struct DefaultAISection: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var tools = ToolsStore.shared
    @State private var pick = AIPrefs.chosen?.rawValue ?? ""
    var body: some View {
        let _ = tools.tick
        let inst = AIRuntime.allCases.filter { $0.installed }
        let auto = inst.first { !HealthCache.unusable($0) } ?? inst.first
        Section("默认 AI（后台问答用哪个）") {
            ZPickerRow(label: "用哪个", selection: $pick, options:
                [("", "自动：" + (auto.map { "开着的第一个能用的（现在是 \($0.label)）" } ?? "现在没有能用的"))]
                + AIRuntime.allCases.filter { inst.contains($0) || pick == $0.rawValue }.map { rt in
                    (rt.rawValue, rt.label + (rt.switchedOff ? "（已关）" : !inst.contains(rt) ? "（没装）" : HealthCache.unusable(rt) ? "（已装，不可用）" : ""))
                })
            .onChange(of: pick) { _, v in AIPrefs.chosen = AIRuntime(rawValue: v); tools.tick += 1 }
            .onChange(of: tools.tick) { _, _ in let c = AIPrefs.chosen?.rawValue ?? ""; if c != pick { pick = c } }
            if inst.isEmpty {
                Text(ToolSwitch.allOffButInstalled ? "外部工具里的 AI 都关掉了，这里没得选。在下面「外部工具」里打开一个。"
                                                   : "本机一个 AI 命令行都没找到。下面「外部工具」里选一个一键安装，装好登录后就能用。")
                    .font(UI.caption).foregroundStyle(Pal.orange)
            } else if let c = AIRuntime(rawValue: pick), !c.installed {
                Text("选的 \(c.label) " + (c.switchedOff ? "关掉了" : "没装") + "，暂时用 \(auto?.label ?? "")。").font(UI.caption).foregroundStyle(Pal.orange)
            } else if let c = AIRuntime(rawValue: pick), let h = HealthCache.get(c), h.state == .unusable {
                Text("选的 \(c.label) 现在不可用：\(h.reason)").font(UI.caption).foregroundStyle(Pal.orange)
            } else {
                Text("一键动作、新建动作时判断怎么做、找可固化的流程、每晚整合、主题卡片都用它。「助手」页签在页签上单独选；回复 Kiro 对话固定用 Kiro。")
                    .font(UI.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 外部工具：一个工具一行。装没装、能不能用、版本和位置、启用开关、操作按钮，登记规则也并在对应工具那一行
struct ExternalToolsSection: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var store = ToolsStore.shared
    /// 测试用：不跑 worktrack，直接给登记规则的样子
    var rulesOverride: [Actions.RuleTarget]? = nil
    @State private var rules: [Actions.RuleTarget] = []
    @State private var ruleMsg: [String: String] = [:]
    var body: some View {
        let groups = ToolRules.group(rules)
        Section {
            Text("桌宠用到的 AI 命令行和 Orca 都在这里：开着的才会被用到（默认 AI、助手页签、后台功能），关掉的哪里都选不到；开关改了马上生效。")
                .font(UI.caption).foregroundStyle(.secondary)
            if store.status.isEmpty && store.checking {
                HStack(spacing: cz(8)) { ProgressView().controlSize(UI.smallControl); Text("正在检测本机装了哪些…").font(UI.caption).foregroundStyle(.secondary) }
            }
            if ToolFinder.find("npm") == nil {
                NodeHintRow()
            }
            if !store.status.isEmpty && ToolSwitch.allOffButInstalled {
                Text("AI 都关掉了：默认 AI 和助手页签现在没得用，打开下面任意一个就行。").font(UI.caption).foregroundStyle(Pal.orange)
            }
            ForEach(ExtTool.all) { t in
                ToolRow(tool: t, rules: groups[t.id] ?? [], ruleMsg: ruleMsg[t.id] ?? "", installRule: { r in installRule(r, t.id) })
            }
            ForEach(groups[""] ?? []) { r in
                RuleRow(rule: r, title: r.name, install: { installRule(r, "") })
            }
            if let m = ruleMsg[""], !m.isEmpty { Text(m).font(UI.caption).foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("外部工具（桌宠用哪些 AI、规则装没装）")
                Spacer()
                if store.checking && !store.status.isEmpty { ProgressView().controlSize(UI.smallControl) }
                Button("重新检测") { store.check(refreshShell: true); reloadRules() }.buttonStyle(.link).font(UI.caption).disabled(store.checking)
            }
        } footer: {
            Text("「登记规则」是写进各工具全局规则里的对话跟进说明，工具按它把对话登记到桌宠。npm 包按本机 npm 自己的设置装（下载源、全局目录都不改），已经装过的照原来的位置更新；官方脚本装在各家默认位置。多数工具装好后要先在终端登录一次。")
                .font(UI.caption).foregroundStyle(.secondary)
        }
        .onAppear { if store.status.isEmpty { store.check() }; reloadRules() }
    }
    /// 规则装没装要跑一次命令行（约 0.1~0.2 秒），放到后台跑，不让打开设置页卡一下
    func reloadRules() {
        if let o = rulesOverride { rules = o; return }
        Task {
            let r = await Task.detached(priority: .userInitiated) { Actions.ruleStatus() }.value
            rules = r
        }
    }
    func installRule(_ r: Actions.RuleTarget, _ id: String) {
        guard rulesOverride == nil else { return }
        let name = r.name
        Task {
            let m = await Task.detached(priority: .userInitiated) { Actions.installRule(name) }.value
            ruleMsg[id] = m.trimmingCharacters(in: .whitespacesAndNewlines)
            reloadRules()
        }
    }
}

/// 登记规则归到哪个工具那一行（按名字认：Kiro…、灵基…；认不出的单独列在最后，键是空串）
enum ToolRules {
    static func toolId(_ name: String) -> String {
        let n = name.lowercased()
        if n.hasPrefix("kiro") { return "kiro-cli" }
        if name.hasPrefix("灵基") || n.hasPrefix("lingee") { return "lingee-cli" }
        if n.hasPrefix("claude") { return "claude" }
        if n.hasPrefix("codex") { return "codex" }
        if n.hasPrefix("zcode") { return "zcode" }
        if n.hasPrefix("orca") { return "orca" }
        return ""
    }
    static func group(_ rules: [Actions.RuleTarget]) -> [String: [Actions.RuleTarget]] {
        Dictionary(grouping: rules, by: { toolId($0.name) })
    }
    /// 子行上的名字：同一个工具只有一份规则时就叫「登记规则」；灵基这种多份的写出是哪一份（正式版、Beta、DevOps）
    static func title(_ r: Actions.RuleTarget, among: [Actions.RuleTarget], tool: ExtTool) -> String {
        guard among.count > 1 else { return "登记规则" }
        var rest = r.name
        for p in ["灵基", "Kiro", "kiro"] where rest.hasPrefix(p) { rest = String(rest.dropFirst(p.count)) }
        rest = rest.trimmingCharacters(in: .whitespaces)
        return "登记规则 · " + (rest.isEmpty ? r.name : rest)
    }
}

/// 登记规则子行：规则文件位置、装没装、更新规则
struct RuleRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var rule: Actions.RuleTarget
    var title: String
    var install: () -> Void
    var body: some View {
        HStack(spacing: cz(8)) {
            Image(systemName: "doc.text").font(UI.caption).foregroundStyle(.secondary)
            Text(title).font(UI.caption)
            Text(rule.path).font(.system(size: cz(10), design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            if !rule.parentExists { Text("本机没装这个客户端").font(UI.caption).foregroundStyle(.secondary) }
            else if rule.installed {
                Badge(text: "规则已装", fg: Pal.green, bg: Pal.green.opacity(0.12))
                Button("更新规则", action: install).controlSize(UI.smallControl)
            } else {
                Badge(text: "规则没装", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                Button("装上规则", action: install).controlSize(UI.smallControl).buttonStyle(.borderedProminent)
            }
        }
        .padding(.leading, cz(14))
    }
}

struct NodeHintRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var body: some View {
        VStack(alignment: .leading, spacing: cz(4)) {
            Text("本机没找到 Node.js（npm），用 npm 装的工具要先装它。").foregroundStyle(Pal.orange)
            HStack(spacing: cz(8)) {
                if ToolFinder.find("brew") != nil { CopyCommand(text: "brew install node") }
                Link("到 nodejs.org 下载", destination: URL(string: "https://nodejs.org")!).font(UI.caption)
            }
        }
    }
}

/// 一行可复制的命令
struct CopyCommand: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var text: String
    @State private var copied = false
    var body: some View {
        HStack(spacing: cz(6)) {
            Text(text).font(.system(size: cz(10), design: .monospaced)).textSelection(.enabled).lineLimit(2)
                .padding(.horizontal, cz(6)).padding(.vertical, cz(3)).background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: cz(4)))
            Button(copied ? "已复制" : "复制") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }.font(UI.caption)
        }
    }
}

struct ToolRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var tool: ExtTool
    var rules: [Actions.RuleTarget] = []
    var ruleMsg: String = ""
    var installRule: (Actions.RuleTarget) -> Void = { _ in }
    @ObservedObject var store = ToolsStore.shared
    @State private var tryMsg = ""
    @State private var trying = false

    var body: some View {
        let st = store.status[tool.id]
        let job = store.jobs[tool.id]
        let _ = store.tick
        let inst = st?.installed == true
        let on = inst && ToolSwitch.allowed(tool.id)
        let health = tool.runtime.flatMap { HealthCache.get($0) }
        let unusable = on && health?.state == .unusable
        let checkingHealth = tool.runtime.map { store.healthChecking.contains($0) } ?? false
        VStack(alignment: .leading, spacing: cz(6)) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: cz(2)) {
                    HStack(spacing: cz(6)) {
                        Text(tool.name).foregroundStyle(inst && !on ? .secondary : .primary)
                        Text(tool.cli).font(.system(size: cz(10), design: .monospaced)).foregroundStyle(.secondary)
                        if let rt = tool.runtime { Text(rt.acpArgs != nil ? "问答 · 助手" : "问答").font(UI.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, cz(5)).padding(.vertical, cz(1)).background(Color.gray.opacity(0.12), in: Capsule()) }
                    }
                    Text(tool.what).font(UI.caption).foregroundStyle(.secondary)
                    if let st, st.installed {
                        Text((st.version.map { "版本 \($0) · " } ?? "") + (st.path ?? "")).font(UI.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                        if !st.note.isEmpty && on { Text(st.note).font(UI.caption).foregroundStyle(Pal.orange) }
                        if !on { Text(tool.runtime == nil && tool.id != "orca" ? "关着：桌宠不用它" : "关着：桌宠不用它，默认 AI、助手页签里都选不到").font(UI.caption).foregroundStyle(.secondary) }
                        if unusable, let h = health {
                            Text("不可用：" + h.reason).font(UI.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        if checkingHealth && on { Text("正在检测能不能用…").font(UI.caption).foregroundStyle(.secondary) }
                    } else if st != nil {
                        Text("没装，先装好才能打开开关").font(UI.caption).foregroundStyle(.secondary)
                    }
                    if !tryMsg.isEmpty { Text(tryMsg).font(UI.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                }
                Spacer()
                if st == nil {
                    EmptyView()
                } else if inst && !on {
                    Badge(text: "已装，已关", fg: .secondary, bg: Color.gray.opacity(0.12))
                } else if inst && unusable {
                    Badge(text: "已装，不可用", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                    if let rt = tool.runtime {
                        Button("重新检测") { store.checkHealth(force: true, only: [rt]) }.disabled(checkingHealth)
                    }
                } else if inst {
                    Badge(text: "已装", fg: Pal.green, bg: Pal.green.opacity(0.12))
                } else {
                    Badge(text: "没装", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                }
                buttons(st, job, on)
                if st != nil {
                    Toggle("启用", isOn: Binding(get: { on }, set: { store.setEnabled(tool, $0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(UI.smallControl)
                        .disabled(!inst)
                        .help(inst ? (on ? "开着：桌宠会用它。关掉后哪里都选不到" : "关着：打开后桌宠才会用它") : "没装，先装好才能打开")
                }
            }
            if let job { JobView(tool: tool, job: job) }
            if tool.id == "yzj-cli", st != nil { YzjSelfRow(toolOn: on) }
            if tool.id == BuildRuntime.toolId, st != nil { BuildStatusRow(installed: inst, on: on) }
            ForEach(rules) { r in RuleRow(rule: r, title: ToolRules.title(r, among: rules, tool: tool), install: { installRule(r) }) }
            if !ruleMsg.isEmpty { Text(ruleMsg).font(UI.caption).foregroundStyle(.secondary).padding(.leading, cz(14)).lineLimit(3) }
        }
        .padding(.vertical, cz(2))
    }

    @ViewBuilder
    func buttons(_ st: ToolStatus?, _ job: InstallJob?, _ on: Bool) -> some View {
        let running = job?.phase == .running
        if let rt = tool.runtime, st?.installed == true, on {
            Button(trying ? "在跑…" : "试一下") {
                trying = true; tryMsg = ""
                let start = Date()
                Task {
                    let r = await AI.tryOut(rt)
                    let s = Int(Date().timeIntervalSince(start))
                    switch r {
                    case .success(let t): tryMsg = "能用，\(s) 秒，回答：\(t.prefix(60))"
                    case .failure(let e): tryMsg = e.msg
                    }
                    trying = false
                }
            }.disabled(trying || running)
        }
        if case .manual = tool.how, st?.installed != true {
            EmptyView()
        } else if case .app(let u) = tool.how {
            if st != nil, st?.installed != true { Link("去官网下载", destination: URL(string: u)!) }
        } else if let st {
            if running {
                Button("停止") { store.stop(tool.id) }
            } else if st.installed {
                Button("更新") { store.install(tool) }
            } else {
                Button("一键安装") { store.install(tool) }.buttonStyle(.borderedProminent)
            }
        }
    }
}

/// 安装过程：进度、输出、失败原因和手动命令
struct JobView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var tool: ExtTool
    var job: InstallJob
    @ObservedObject var store = ToolsStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: cz(6)) {
            HStack(spacing: cz(6)) {
                switch job.phase {
                case .running:
                    ProgressView().controlSize(UI.smallControl)
                    Text(job.update ? "正在更新…" : "正在安装…").font(UI.caption)
                case .ok:
                    Text(job.update ? "更新好了" : "装好了").font(UI.caption).foregroundStyle(Pal.green)
                    if let v = store.status[tool.id]?.version { Text("版本 \(v)").font(UI.caption).foregroundStyle(.secondary) }
                    if let rt = tool.runtime, !job.update { Text("第一次用先在终端运行 \(rt.loginHint) 登录").font(UI.caption).foregroundStyle(.secondary) }
                case .failed:
                    Text(job.update ? "没更新成" : "没装成").font(UI.caption).foregroundStyle(.red)
                }
                Spacer()
                if job.phase != .running { Button("收起") { store.dismiss(tool.id) }.buttonStyle(.link).font(UI.caption) }
            }
            if !job.command.isEmpty && job.phase == .running {
                Text("$ " + job.command).font(.system(size: cz(10), design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !job.output.isEmpty {
                ScrollViewReader { p in
                    ScrollView {
                        Text(job.output).font(.system(size: cz(10), design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled).id("out")
                    }
                    .frame(height: cz(96))
                    .padding(cz(6)).background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: cz(6)))
                    .onChange(of: job.output.count) { _, _ in p.scrollTo("out", anchor: .bottom) }
                }
            }
            if job.phase == .failed {
                if let e = job.error { Text(e).font(UI.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                HStack(spacing: cz(8)) {
                    Text("手动安装：").font(UI.caption).foregroundStyle(.secondary)
                    CopyCommand(text: tool.manualCommand)
                    if !tool.site.isEmpty, let u = URL(string: tool.site) { Link("官网说明", destination: u).font(UI.caption) }
                }
            }
        }
        .padding(cz(8)).background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: cz(8)))
    }
}

/// 云之家命令行下面的子行：在手机云之家里给自己发消息，交给总管处理。默认关，改了马上生效
struct YzjSelfRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var toolOn: Bool
    @ObservedObject var yzj = YzjSelfChat.shared
    var body: some View {
        let on = yzj.switchOn
        VStack(alignment: .leading, spacing: cz(3)) {
            HStack(spacing: cz(8)) {
                Image(systemName: "iphone").font(UI.caption).foregroundStyle(.secondary)
                Text("手机上给自己发消息，交给\(bossName)").font(UI.caption)
                Spacer()
                Toggle("给自己发消息交给\(bossName)", isOn: Binding(get: { on && toolOn }, set: { yzj.switchOn = $0 }))
                    .toggleStyle(.switch).labelsHidden().controlSize(UI.smallControl)
                    .disabled(!toolOn)
                    .help(toolOn ? "" : "先打开上面的云之家命令行")
            }
            Text("在云之家里给自己发一句文字，\(bossName)照常处理（也会分给别的 bot），先回「收到」，做完把结果发回来；对话在「助手」页签里也看得到。桌宠自己发回的不算指令，图片和文件不管。")
                .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if on && toolOn && !yzj.status.isEmpty {
                Text(yzj.status).font(UI.caption).foregroundStyle(yzj.problem ? Pal.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if on && toolOn && (yzj.lastOK != nil || yzj.rateUntil != nil) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(yzj.pulse(ctx.date)).font(UI.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.leading, cz(14))
    }
}

/// 灵基 Build 那一行下面：能不能用、有几个智能体可选；不能用时写原因（没登录、本机 Build 没开……）
struct BuildStatusRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var installed: Bool
    var on: Bool
    @ObservedObject var store = ToolsStore.shared
    var body: some View {
        let _ = store.tick
        let h = BuildRuntime.health
        VStack(alignment: .leading, spacing: cz(3)) {
            if !installed {
                Text("装好 linky 命令行、登录后才能打开。").font(UI.caption).foregroundStyle(.secondary)
            } else if on {
                HStack(spacing: cz(8)) {
                    Image(systemName: "person.2.wave.2").font(UI.caption).foregroundStyle(.secondary)
                    if store.buildChecking {
                        ProgressView().controlSize(UI.smallControl)
                        Text("正在看 Build 能不能用…").font(UI.caption).foregroundStyle(.secondary)
                    } else if let h, h.state == .unusable {
                        Text("现在用不了：" + h.reason).font(UI.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    } else if let h, h.state == .ok {
                        Text("能用：" + h.reason).font(UI.caption).foregroundStyle(Pal.green)
                    } else {
                        Text("还没检测过").font(UI.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("重新检测") { store.checkBuild(force: true) }.controlSize(UI.smallControl).disabled(store.buildChecking)
                }
                Text("\(bossName)分派时先看 Build 有哪些智能体，按事情挑一个（或不指定、用第一个）；Build 的对话不能选智能体团队，团队只在工作项的一键执行里用。没登录或检测出用不了时，助手里选不到它。")
                    .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, cz(14))
    }
}
