import AppKit
import SwiftUI

// MARK: - 设置页：默认 AI、外部工具（启用开关、一键安装/更新）

struct DefaultAISection: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject private var tools = ToolsStore.shared
    @AppStorage(AIPrefs.key) private var pick = ""

    var body: some View {
        let _ = tools.tick
        let installed = AIRuntime.allCases.filter { $0.installed }
        let auto = installed.first { !HealthCache.unusable($0) } ?? installed.first
        let active = installed.first { $0.rawValue == pick } ?? auto
        Section("AI 运行时与模型") {
            if let active {
                VStack(alignment: .leading, spacing: cz(5)) {
                    HStack(spacing: cz(12)) {
                        Text("功能").frame(width: cz(116), alignment: .leading)
                        Text("运行时").frame(maxWidth: .infinity, alignment: .leading)
                        Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: cz(12))).foregroundStyle(.secondary)
                    .padding(.horizontal, cz(8))
                    HStack(spacing: cz(12)) {
                        Text("后台默认").fontWeight(.semibold).frame(width: cz(116), alignment: .leading)
                        AIChoice(title: pick == "" ? "自动 · " + active.label : active.label, filled: true) {
                            [ZMenuItem(title: "自动选择", checked: pick.isEmpty) { pick = "" }, .divider] +
                            installed.map { rt in
                                ZMenuItem(title: rt.label, checked: pick == rt.rawValue) { pick = rt.rawValue }
                            }
                        }
                        ModelChoice(feature: .background, rt: active).id(active)
                    }
                    .padding(cz(8)).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: cz(7)))
                    .onChange(of: pick) { _, _ in tools.tick += 1 }
                    if !pick.isEmpty && active.rawValue != pick {
                        Text("原运行时不可用，暂用\(active.label)").font(UI.caption).foregroundStyle(Pal.orange)
                    } else if let h = HealthCache.get(active), h.state == .unusable {
                        Text("\(active.label) 不可用：\(h.reason)").font(UI.caption).foregroundStyle(Pal.orange)
                    }
                    ForEach(FeatureAI.allCases.dropFirst(), id: \.self) { feature in
                        if feature == .issue {
                            Divider().padding(.vertical, cz(3))
                        }
                        FeatureRow(feature: feature, installed: installed, fallback: active)
                    }
                    Divider().padding(.vertical, cz(3))
                    Label("链条表示跟随后台默认值，最后两项的运行时跟随助手。", systemImage: "link")
                        .font(.system(size: cz(11))).foregroundStyle(.secondary)
                        .padding(.horizontal, cz(8))
                }
                .font(UI.body).padding(.vertical, cz(5))
            } else {
                Text("请先在下方「外部工具」中安装并启用 AI。").foregroundStyle(.secondary)
            }
        }
    }
}

private struct FeatureRow: View {
    let feature: FeatureAI
    let installed: [AIRuntime]
    let fallback: AIRuntime
    @AppStorage private var runtime: String

    init(feature: FeatureAI, installed: [AIRuntime], fallback: AIRuntime) {
        self.feature = feature
        self.installed = installed
        self.fallback = fallback
        _runtime = AppStorage(wrappedValue: "", feature.runtimeKey)
    }

    var body: some View {
        let choices = installed.filter { !feature.acp || ($0.acpArgs != nil && !HealthCache.unusable($0)) }
        let active = feature.acp ? feature.backend()?.runtime : choices.first { $0.rawValue == runtime } ?? fallback
        let follow = feature.acp ? "跟随助手" : "跟随后台默认"
        let unavailable = !runtime.isEmpty && runtime != active?.rawValue
        HStack(spacing: cz(12)) {
            Text(feature.label).frame(width: cz(116), alignment: .leading)
            AIChoice(title: (unavailable ? "暂用 " : "") + (active?.label ?? "不可用"), linked: runtime.isEmpty) {
                [ZMenuItem(title: follow, checked: runtime.isEmpty) { runtime = "" }, .divider] +
                choices.map { rt in
                    ZMenuItem(title: rt.label, checked: rt.rawValue == runtime) { runtime = rt.rawValue }
                }
            }
            .disabled(choices.isEmpty)
            .help(unavailable ? "所选运行时不可用" : follow + "或单独指定运行时")
            if let active {
                ModelChoice(feature: feature, rt: active).id(active)
            } else {
                Text("需启用 Kiro 或灵基").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(.horizontal, cz(8))
    }
}

private struct AIChoice: View {
    let title: String
    var linked = false
    var filled = false
    let items: () -> [ZMenuItem]
    @State private var hover = false
    @State private var frame = CGRect.zero

    var body: some View {
        Button { ZMenuPopper.pop(items(), below: frame) } label: {
            HStack(spacing: cz(5)) {
                if linked { Image(systemName: "link").font(.system(size: cz(10))) }
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: cz(9), weight: .medium)).foregroundStyle(.secondary)
            }
            .foregroundStyle(linked && !hover ? Color.secondary : Color.primary)
            .padding(.horizontal, cz(8)).frame(maxWidth: .infinity, minHeight: cz(28))
            .background(Color.primary.opacity(hover ? 0.11 : filled ? 0.075 : 0.035), in: RoundedRectangle(cornerRadius: cz(5)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
        .background(GeometryReader { g in
            Color.clear.onAppear { frame = g.frame(in: .global) }
                .onChange(of: g.frame(in: .global)) { _, f in frame = f }
        })
        .help(title)
    }
}

/// 外部工具：一个工具一行。装没装、能不能用、版本和位置、启用开关、操作按钮
struct ExternalToolsSection: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var store = ToolsStore.shared
    var body: some View {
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
                ToolRow(tool: t)
            }
        } header: {
            HStack {
                Text("外部工具（桌宠用哪些 AI）")
                Spacer()
                if store.checking && !store.status.isEmpty { ProgressView().controlSize(UI.smallControl) }
                Button("重新检测") { store.check(refreshShell: true) }.buttonStyle(.link).font(UI.caption).disabled(store.checking)
            }
        } footer: {
            Text("npm 包按本机 npm 自己的设置装（下载源、全局目录都不改），已经装过的照原来的位置更新；官方脚本装在各家默认位置。多数工具装好后要先在终端登录一次。")
                .font(UI.caption).foregroundStyle(.secondary)
        }
        .onAppear { if store.status.isEmpty { store.check() } }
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
            if tool.id == BuildRuntime.toolId, st != nil { BuildStatusRow(installed: inst, on: on) }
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
                if !st.managedByChatGPT { Button("更新") { store.install(tool) } }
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

/// 设置里的「云之家」：在云之家里发给自己的消息交给总管处理。改了马上生效，关掉就不再查云之家
struct YzjSection: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var yzj = YzjSelfChat.shared
    @ObservedObject var tools = ToolsStore.shared
    var body: some View {
        let _ = tools.tick
        let toolOn = ToolSwitch.isOn("yzj-cli")
        let on = yzj.switchOn
        Section("云之家") {
            Toggle("云之家接入", isOn: Binding(get: { on && toolOn }, set: { yzj.switchOn = $0 }))
                .disabled(!toolOn)
            Text(!toolOn ? "要先在下面「外部工具」里装好并打开云之家命令行，才能打开。"
                 : on ? "开着：新 AI 待办会发到云之家自聊，引用通知即可处理。你在云之家里发给自己的消息，交给\(bossName)处理，结果发回同一个对话；对话在「助手」页签里也看得到。优先通过小灵检查新消息，小灵不可用时自动独立监听。关闭后两种方式都停止。"
                      : "关着：不查云之家，发给自己的消息不接收、不回复。再打开时只收打开之后发的，关着期间发的不补。")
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

private struct ModelChoice: View {
    let feature: FeatureAI
    let rt: AIRuntime
    @ObservedObject private var catalog = ModelCatalog.shared
    @AppStorage private var saved: String?
    @AppStorage private var backgroundModel: String?
    @State private var custom = false
    @State private var draft = ""
    @State private var local: [ModelOpt] = []

    init(feature: FeatureAI, rt: AIRuntime) {
        self.feature = feature
        self.rt = rt
        _saved = AppStorage(feature.modelKey(rt))
        _backgroundModel = AppStorage(FeatureAI.background.modelKey(rt))
    }

    private var options: [ModelOpt] {
        if let b = AssistBackend(rawValue: rt.rawValue) { return catalog.options(b) }
        return local
    }

    private func name(_ id: String?) -> String {
        guard let id, !id.isEmpty else {
            if let b = AssistBackend(rawValue: rt.rawValue), let current = catalog.entry(b)?.defaultId, !current.isEmpty {
                return "默认 · " + catalog.name(b, current)
            }
            return "工具默认"
        }
        return options.first { $0.id == id }?.name ?? id
    }

    var body: some View {
        let b = AssistBackend(rawValue: rt.rawValue)
        let inherits = feature != .background && !feature.acp
        let linked = inherits && saved == nil
        let selected = saved ?? (inherits ? backgroundModel : nil)
        let title = name(selected)
        AIChoice(title: title, linked: linked && rt != .zcode, filled: feature == .background) {
            var items: [ZMenuItem] = []
            if inherits {
                items.append(ZMenuItem(title: "跟随后台默认 · " + name(backgroundModel), checked: linked) { saved = nil })
            }
            items.append(ZMenuItem(title: name(nil), checked: !linked && (saved ?? "").isEmpty) { saved = "" })
            items.append(.divider)
            for opt in options {
                items.append(ZMenuItem(title: opt.name == opt.id ? opt.name : "\(opt.name) · \(opt.id)", checked: saved == opt.id) { saved = opt.id })
            }
            if let saved, !saved.isEmpty, !options.contains(where: { $0.id == saved }) {
                items.append(ZMenuItem(title: saved, checked: true))
            }
            items.append(.divider)
            items.append(ZMenuItem(title: "手填模型 ID…") { draft = selected ?? ""; custom = true })
            if let b {
                if catalog.error(b) != nil && options.isEmpty {
                    items.append(ZMenuItem(title: "未获取到模型，可手填 ID", enabled: false))
                }
                items.append(ZMenuItem(title: catalog.isLoading(b) ? "正在加载模型…" : "刷新模型列表", enabled: !catalog.isLoading(b)) {
                    catalog.ensure(b, force: true)
                })
            }
            return items
        }
        .disabled(rt == .zcode)
        .help(rt == .zcode ? "ZCode 仅支持工具默认" : title)
        .alert("手填 \(rt.label) 模型 ID", isPresented: $custom) {
            TextField("模型 ID", text: $draft)
            Button("取消", role: .cancel) {}
            Button("保存") { saved = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .onAppear {
            if let b { catalog.ensure(b) }
            if rt == .claude { local = ["sonnet", "opus", "haiku"].map { ModelOpt(id: $0, name: $0.capitalized) } }
            if rt == .codex { local = Self.codexModels() }
        }
    }

    private static func codexModels() -> [ModelOpt] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: home + "/models_cache.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["models"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard row["visibility"] as? String == "list", let id = row["slug"] as? String else { return nil }
            return ModelOpt(id: id, name: row["display_name"] as? String ?? id)
        }
    }
}
