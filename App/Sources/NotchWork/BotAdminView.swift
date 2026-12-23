import AppKit
import SwiftUI

// MARK: - 客户端「助手」页：左边总管 + 所有 bot，右边是选中那个的详情。直接改、改了就存，没有「编辑 / 保存」按钮。

@MainActor
final class BotAdminModel: ObservableObject {
    @Published var entries: [BotAdmin.Entry] = []
    @Published var selected: String = BotAdmin.coordinatorKey
    /// 新建：填名字的那一行
    @Published var newName = ""
    @Published var newError = ""

    /// 右边显示「添加外部 bot」时选中的是这个
    static let addExtKey = "__addext"

    init() { reload() }

    func reload() {
        BotMigrate.run()
        entries = BotAdmin.entries()
        if selected != Self.addExtKey, !entries.contains(where: { $0.key == selected }) { selected = BotAdmin.coordinatorKey }
    }

    func create() {
        do {
            let k = try BotAdmin.create(name: newName)
            newName = ""; newError = ""
            reload(); selected = k
        } catch { newError = BotAdmin.reason(error) }
    }
}

@MainActor
private extension BotAdmin.Entry {
    var chatQuote: ChatQuote {
        let summary: String
        switch kind {
        case .coordinator: summary = "总管 · 负责分派任务"
        case .external: summary = ExternalBots.get(key)?.source.short ?? "外部助手"
        case .builtin, .custom:
            summary = (try? BotAdmin.doc(key)).map { ChatQuote.clip($0.brief, 600) } ?? "本地助手"
        }
        return ChatQuote(key: "bot:" + key, kind: "助手", title: name, body: error ?? summary, context: "助手标识 " + key)
    }
}

struct BotsView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    /// 一打开就选中的（截图用）
    var initial: String? = nil
    @StateObject private var m = BotAdminModel()
    @State private var creating = false
    @FocusState private var naming: Bool

    var body: some View {
        HStack(spacing: 0) {
            ClientRail(keys: m.entries.map(\.key), selection: m.selected, select: { m.selected = $0 }) {
                group("总管", .coordinator)
                group("内置", .builtin)
                group("自定义", .custom)
                group("外部", .external)
            } footer: {
                VStack(alignment: .leading, spacing: cz(6)) {
                    if creating {
                        HStack {
                            TextField("助手名称，回车创建", text: $m.newName)
                                .focused($naming).onAppear { naming = true }
                                .textFieldStyle(ZFieldStyle())
                                .onSubmit { m.create(); if m.newError.isEmpty { creating = false } }
                            Button("取消") { creating = false; m.newName = ""; m.newError = "" }
                        }
                        if !m.newError.isEmpty { Text(m.newError).font(UI.caption).foregroundStyle(Pal.red).fixedSize(horizontal: false, vertical: true) }
                    } else {
                        HStack(spacing: cz(14)) {
                            Button { creating = true } label: { Label("新建", systemImage: "plus") }
                                .help("新建助手")
                            Button { m.selected = BotAdminModel.addExtKey } label: {
                                Label("接入外部", systemImage: "link")
                            }.help("添加 Orca 或灵基 Build 助手")
                        }.buttonStyle(.borderless).font(UI.callout).foregroundStyle(UI.accent)
                    }
                }
            }
            Group {
                if m.selected == BotAdminModel.addExtKey {
                    ExtAddView(model: m)
                } else if let e = m.entries.first(where: { $0.key == m.selected }) {
                    Group {
                        if let err = e.error { BrokenDetail(entry: e, error: err, model: m) }
                        else if e.kind == .external { ExtDetail(key: e.key, model: m).id(e.key) }
                        else if e.kind == .coordinator { CoordinatorDetail(model: m).id("coordinator") }
                        else { BotDetail(key: e.key, model: m).id(e.key) }
                    }.quoteMenu { e.chatQuote }
                } else {
                    Text("左边选一个").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { if let k = initial { m.selected = k } }   // 刚建好的 BotAdminModel 已经读过一遍，不再重复读
    }

    @ViewBuilder private func group(_ title: String, _ kind: BotAdmin.Kind) -> some View {
        let entries = m.entries.filter { $0.kind == kind }
        if !entries.isEmpty {
            Text(title).font(UI.meta.weight(.medium)).foregroundStyle(.secondary)
                .padding(.leading, cz(9)).padding(.top, kind == .coordinator ? cz(3) : cz(10))
                .padding(.bottom, cz(2))
            ForEach(entries) { entry in
                row(entry).id(entry.key)
            }
        }
    }

    private func icon(_ e: BotAdmin.Entry) -> String {
        if e.kind == .coordinator { return "sparkles" }
        if e.kind == .external { return "arrow.up.forward.app" }
        return ["todo": "checklist", "note": "note.text", "run": "waveform.path.ecg",
                "conv": "text.bubble", "action": "bolt", "issue": "tray.full",
                "code": "chevron.left.forwardslash.chevron.right", "memory": "brain"][e.key] ?? "person.crop.circle"
    }

    private func row(_ e: BotAdmin.Entry) -> some View {
        ClientRailRow(title: e.name, icon: icon(e), selected: m.selected == e.key, select: { m.selected = e.key }) {
            if e.error != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange)
            } else if BotAdmin.isModified(e.key) {
                Circle().fill(UI.accent).frame(width: cz(5), height: cz(5)).help("已修改")
            }
            if e.kind == .external, let source = ExternalBots.get(e.key)?.source.short {
                Text(source).font(UI.caption).foregroundStyle(.secondary).fixedSize()
            }
        }.quoteMenu { e.chatQuote }
    }
}

/// 点两下才生效的按钮（删除、恢复默认这类）：第一下变成「再点一次…」，3 秒内再点才做
struct TwoClickButton: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var title: String
    var confirm: String
    var action: () -> Void
    @State private var armed = false
    var body: some View {
        Button(armed ? confirm : title) {
            if armed { armed = false; action() }
            else {
                armed = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { armed = false }
            }
        }
        .foregroundStyle(armed ? Pal.red : .primary)
    }
}

/// 读不出来的：写原因，能重新读、恢复默认（内置改过的）或删掉（自己建的）
struct BrokenDetail: View {
    @ObservedObject private var zoom = ClientZoom.shared
    var entry: BotAdmin.Entry
    var error: String
    @ObservedObject var model: BotAdminModel
    var body: some View {
        VStack(alignment: .leading, spacing: cz(10)) {
            Text(entry.name).font(UI.title3.bold()).lineLimit(1).truncationMode(.tail).help(entry.name)
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange)
            HStack {
                Button("重新读一次") { model.reload() }
                if entry.kind != .coordinator && BotAdmin.isModified(entry.key) {
                    TwoClickButton(title: "恢复默认", confirm: "再点一次，改动不要了") { BotAdmin.restore(entry.key); model.reload() }
                } else if entry.kind == .custom {
                    TwoClickButton(title: "删除", confirm: "再点一次删除") { try? BotAdmin.delete(entry.key); model.reload() }
                }
            }
        }.padding(UI.pad)
    }
}

struct BotDetail: View {
    @ObservedObject private var zoom = ClientZoom.shared
    let key: String
    @ObservedObject var model: BotAdminModel
    @State private var doc: BotDoc? = nil
    @State private var loadError = ""
    @State private var nameError = ""
    @State private var saveError = ""
    @State private var builtin = false
    @State private var modified = false

    var body: some View {
        ScrollView {
            if let _ = doc {
                form
            } else {
                Label(loadError.isEmpty ? "读取中…" : loadError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange).padding(UI.pad)
            }
        }
        .onAppear(perform: load)
    }

    private var binding: Binding<BotDoc> { Binding(get: { doc ?? BotDoc(key: key, name: "", brief: "", caps: [], builtin: false) }, set: { doc = $0; save() }) }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: cz(14)) {
            HStack {
                Text(doc?.name ?? key).font(UI.title3.bold())
                if builtin { Badge(text: "内置", fg: .secondary, bg: Color.gray.opacity(0.15)) } else { Badge(text: "自定义", fg: Pal.green, bg: Pal.green.opacity(0.12)) }
                if modified { Text("改过，和内置那份不同").font(UI.caption).foregroundStyle(.secondary) }
                Spacer()
                if builtin {
                    if modified { TwoClickButton(title: "恢复默认", confirm: "再点一次，改动不要了") { BotAdmin.restore(key); load(); model.reload() } }
                } else {
                    TwoClickButton(title: "删除", confirm: "再点一次删除") {
                        do { try BotAdmin.delete(key); model.reload() } catch { saveError = BotAdmin.reason(error) }
                    }
                }
            }
            Text(builtin ? "改了就存，助手页签下一轮就用上；重装桌宠不会盖掉你的修改，想回到桌宠自带的那份就点「恢复默认」。"
                         : "改了就存，助手页签下一轮就用上。")
                .font(UI.caption).foregroundStyle(.secondary)

            field("名字", hint: "\(bossName)和别的 bot 都按这个名字认它") {
                TextField("名字", text: binding.name).textFieldStyle(ZFieldStyle())
                if !nameError.isEmpty { err(nameError) }
            }
            field("负责的事项", hint: "\(bossName)按这个决定交不交给它，别的 bot 也按这个找它帮忙；想写多少写多少，回车换行") {
                // 多行：随内容长高，不限行数
                TextField("它负责什么、主人通常会怎么说、有什么要注意的", text: binding.brief, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: cz(13)))
                    .lineLimit(1...)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, cz(7)).padding(.vertical, cz(5))
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: cz(5)))
                    .overlay(RoundedRectangle(cornerRadius: cz(5)).stroke(Color.gray.opacity(0.35)))
            }
            field("拥有的能力", hint: "勾上的它能直接用，用法桌宠会自动告诉它；没勾的需要时会找负责的 bot 帮忙") {
                ForEach(AssistFiles.groups, id: \.self) { g in
                    Toggle(isOn: Binding(get: { doc?.caps.contains(g) ?? false }, set: { on in
                        guard var d = doc else { return }
                        d.caps = AssistFiles.groups.filter { $0 == g ? on : d.caps.contains($0) }
                        doc = d; save()
                    })) { Text(BotAdmin.capLabel(g)) }
                    .toggleStyle(.checkbox)
                }
            }
            Text("怎么叫别的 bot 不用写：桌宠会把别的 bot 是谁、怎么叫告诉每个 bot，它只在自己的能力做不了时才叫。")
                .font(UI.caption).foregroundStyle(.secondary)
            BotRuntimeFields(key: key, field: field)
            if !saveError.isEmpty { err(saveError) }
        }
        .padding(UI.pad)
    }

    func field<C: View>(_ title: String, hint: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: cz(4)) {
            HStack(alignment: .firstTextBaseline) { Text(title).font(UI.headline); Text(hint).font(UI.caption).foregroundStyle(.secondary) }
            c()
        }
    }
    func err(_ s: String) -> some View { Text(s).font(UI.caption).foregroundStyle(Pal.red).fixedSize(horizontal: false, vertical: true) }

    func load() {
        do {
            doc = try BotAdmin.doc(key); loadError = ""
        } catch { doc = nil; loadError = BotAdmin.reason(error) }
        builtin = BotAdmin.isBuiltin(key)
        modified = BotAdmin.isModified(key)
        nameError = ""; saveError = ""
    }

    func save() {
        guard let d = doc else { return }
        do {
            nameError = try BotAdmin.save(d) ?? ""
            saveError = ""
        } catch { saveError = "没存上：" + BotAdmin.reason(error) }
        modified = BotAdmin.isModified(key)
        if nameError.isEmpty, let i = model.entries.firstIndex(where: { $0.key == key }), model.entries[i].name != d.name {
            model.entries[i].name = d.name
        }
    }

}

struct CoordinatorDetail: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var model: BotAdminModel
    @State private var text = ""
    @State private var loaded = false
    @State private var error = ""
    @State private var modified = false

    var body: some View {
        VStack(alignment: .leading, spacing: cz(12)) {
            HStack {
                Text(bossName).font(UI.title3.bold()).lineLimit(1).truncationMode(.tail).help(bossName)
                Badge(text: "总管", fg: UI.accent, bg: UI.accent.opacity(0.12))
                if modified { Text("改过，和内置那份不同").font(UI.caption).foregroundStyle(.secondary) }
                Spacer()
                if modified { TwoClickButton(title: "恢复默认", confirm: "再点一次，改动不要了") { BotAdmin.restore(BotAdmin.coordinatorKey); load(); model.reload() } }
            }
            Text("分派规则决定由哪个助手接手任务。修改会自动保存，下次提问时生效。")
                .font(UI.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            BossRuntimeLine()
            if loaded && !text.contains("{{HELPERS}}") {
                Text("说明里没有 {{HELPERS}}：\(bossName)看不到 bot 名单，就不知道能分给谁").font(UI.caption).foregroundStyle(Pal.red)
            }
            HStack {
                Text("分派规则").font(UI.section)
                Spacer()
                Text("{{HELPERS}} 助手名单  ·  {{CLI}} 命令行").font(UI.caption).foregroundStyle(.secondary)
            }
            TextEditor(text: Binding(get: { text }, set: { text = $0; save() }))
                .font(.system(size: cz(12), design: .monospaced))
                .scrollContentBackground(.hidden)
                .uiCard(padding: cz(12))
                .disabled(!loaded)
            if !error.isEmpty { Text(error).font(UI.caption).foregroundStyle(Pal.red) }
        }
        .padding(UI.pad)
        .onAppear(perform: load)
    }

    func load() {
        do { text = try BotAdmin.coordinatorText(); loaded = true; error = "" }
        catch { loaded = false; self.error = BotAdmin.reason(error) }
        modified = BotAdmin.isModified(BotAdmin.coordinatorKey)
    }
    func save() {
        guard loaded else { return }
        do { try BotAdmin.saveCoordinator(text); error = "" } catch { self.error = "没存上：" + BotAdmin.reason(error) }
        modified = BotAdmin.isModified(BotAdmin.coordinatorKey)
    }
}

/// bot 详情里的「用哪个 AI」「模型」：默认跟随总管，改了马上存，下一次派给它就用上
struct BotRuntimeFields<F: View>: View {
    @ObservedObject private var zoom = ClientZoom.shared
    let key: String
    let field: (String, String, () -> AnyView) -> F
    @ObservedObject var cat = ModelCatalog.shared
    @ObservedObject var tools = ToolsStore.shared
    @State private var rt = BotRuntime()
    @State private var manual = false
    @State private var typed = ""

    init(key: String, field: @escaping (String, String, () -> AnyView) -> F) { self.key = key; self.field = field }

    private static var followTag: String { "__follow" }
    private static var manualTag: String { "__manual" }
    private static var defaultTag: String { "__default" }

    var body: some View {
        _ = tools.tick
        let boss = AssistantStore.shared
        return VStack(alignment: .leading, spacing: cz(14)) {
            field("用哪个 AI", "默认跟着\(bossName)（在弹窗助手页签顶上切）") {
                AnyView(ZPicker(selection: Binding(get: { rt.ai ?? Self.followTag }, set: { v in
                    rt.ai = v == Self.followTag ? nil : v
                    rt.model = nil; manual = false; typed = ""
                    save()
                    if let b = rt.ai.flatMap({ AssistBackend(rawValue: $0) }) { cat.ensure(b) }
                }), options: [(Self.followTag, "跟随\(bossName)（现在是 \(boss.backend.label) · \(cat.name(boss.backend, boss.model))）")]
                    + AssistBackend.allCases.map { b in (b.rawValue, b.label + (AssistRuntimes.unusableWhy(b.rawValue).map { "（现在用不了：\($0)）" } ?? "")) }
                    + (rt.ai.flatMap { ai in AssistBackend(rawValue: ai) == nil ? [(ai, ai + "（桌宠已经不支持了）")] : nil } ?? [])
                ).frame(maxWidth: cz(360), alignment: .leading))
            }
            field("模型", rt.ai == nil ? "跟着\(bossName)用的模型" : "「默认」就是这个 AI 自己的默认模型；列表是从它那里取来的，没有的可以手填") {
                AnyView(modelControl)
            }
            if let ai = rt.ai {
                if let why = AssistRuntimes.unusableWhy(ai) {
                    Label("\(AssistRuntimes.label(ai)) 现在用不了（\(why)）：派给它时会先用\(bossName)的，并在回复卡片上说一句", systemImage: "exclamationmark.triangle.fill")
                        .font(UI.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text((ai == AssistBackend.build.rawValue ? "用灵基 Build 时，\(bossName)分派给它时会看 Build 有哪些智能体，按事情替它挑一个（或不指定），并写一句为什么。" : "")
                         + "选的 AI 以后被关掉、卸掉或用不了时，这个 bot 会自动用\(bossName)的，并在它的回复卡片上说一句。")
                        .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear {
            rt = AssistRuntimes.get(key)
            if let b = rt.ai.flatMap({ AssistBackend(rawValue: $0) }) {
                cat.ensure(b)
                if let m = rt.model, !cat.options(b).contains(where: { $0.id == m }) { manual = true; typed = m }
            }
        }
    }

    @ViewBuilder private var modelControl: some View {
        if let b = rt.ai.flatMap({ AssistBackend(rawValue: $0) }) {
            let opts = cat.options(b)
            VStack(alignment: .leading, spacing: cz(6)) {
                HStack(spacing: cz(8)) {
                    ZPicker(selection: Binding(get: { manual ? Self.manualTag : (rt.model ?? Self.defaultTag) }, set: { v in
                        if v == Self.manualTag { manual = true; typed = rt.model ?? ""; return }
                        manual = false; typed = ""
                        rt.model = v == Self.defaultTag ? nil : v
                        save()
                    }), options: [(Self.defaultTag, cat.defaultLabel(b))]
                        + opts.map { o in (o.id, o.name == o.id ? o.id : "\(o.name)（\(o.id)）") }
                        + [(Self.manualTag, "手填…")]
                    ).frame(maxWidth: cz(360), alignment: .leading)
                    if cat.isLoading(b) { ProgressView().controlSize(UI.smallControl); Text("正在取模型列表…").font(UI.caption).foregroundStyle(.secondary) }
                }
                if manual {
                    TextField("模型名，比如 \(opts.first?.id ?? "工具里显示的模型编号")", text: Binding(get: { typed }, set: { typed = $0; rt.model = $0; save() }))
                        .textFieldStyle(ZFieldStyle()).frame(maxWidth: cz(360))
                }
                if !cat.isLoading(b) && opts.isEmpty {
                    Text("没取到 \(b.label) 的模型列表" + (cat.error(b).map { "（\($0)）" } ?? "") + "，可以选「手填…」")
                        .font(UI.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if rt.ai == nil {
            Text("跟随\(bossName)").foregroundStyle(.secondary)
        } else {
            Text("跟随\(bossName)（选的 AI 桌宠已经不支持了）").foregroundStyle(.secondary)
        }
    }

    private func save() { AssistRuntimes.set(key, rt) }
}

/// 总管详情里写一句它现在用哪个 AI、哪个模型（在弹窗里切）
struct BossRuntimeLine: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var a = AssistantStore.shared
    @ObservedObject var cat = ModelCatalog.shared
    var body: some View {
        HStack(spacing: cz(6)) {
            Image(systemName: "cpu").foregroundStyle(UI.accent)
            Text(a.backend.label).fontWeight(.medium)
            Text("·")
            Text(cat.name(a.backend, a.model)).lineLimit(1).truncationMode(.middle)
        }
        .font(UI.meta).foregroundStyle(.secondary)
        .help("在底部展开助手对话可切换模型。其他助手默认跟随总管，也可以单独设置。")
    }
}

// MARK: - 外部 bot：添加（挑来源、挑对象，点「添加」才注册）和详情（改名字、职责，移除）

struct ExtAddView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @ObservedObject var model: BotAdminModel
    @State private var source: ExtSource = .orca
    @State private var items: [ExtCandidate] = []
    @State private var loading = false
    @State private var error = ""
    @State private var addError = ""
    @State private var tick = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: cz(12)) {
                Text("添加外部 bot").font(UI.title3.bold())
                Text("把别处的 bot 加进来，\(bossName)和别的 bot 才能叫它；没加进来的谁都叫不到。加进来的按它自己那边的规矩和权限做事，桌宠只转交任务、把回复带回来。")
                    .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: cz(6)) {
                    ForEach(ExtSource.allCases) { s in
                        Button { source = s } label: {
                            Text(s.label).font(.system(size: cz(13), weight: source == s ? .semibold : .regular))
                                .padding(.horizontal, cz(12)).padding(.vertical, cz(5))
                                .background(source == s ? UI.accent.opacity(0.15) : Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: cz(6)))
                                .foregroundStyle(source == s ? UI.accent : .primary)
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    if loading { ProgressView().controlSize(UI.smallControl) }
                    Button("刷新") { tick += 1 }.disabled(loading)
                }
                Text(source == .orca ? "名单是 Orca 里现有的 bot。\(bossName)派活给它时，接着它上次在做的事就续在上次那个 Orca 对话里，新的事新开一个对话。"
                                     : "名单是本机灵基 Build 能选的智能体，每个智能体单独加。Build 不能接着原来的会话说，接着聊时桌宠会把前几轮的摘要带上新开。")
                    .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(UI.callout).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true)
                } else if !loading && items.isEmpty {
                    Text("没有可添加的对象").foregroundStyle(.secondary)
                }
                ForEach(items) { c in row(c) }
                if !addError.isEmpty { Text(addError).font(UI.caption).foregroundStyle(Pal.red) }
            }
            .padding(UI.pad)
        }
        .task(id: "\(source.rawValue)-\(tick)") { await load() }
    }

    private func row(_ c: ExtCandidate) -> some View {
        let reg = ExternalBots.registered(c)
        return HStack(alignment: .top, spacing: cz(10)) {
            VStack(alignment: .leading, spacing: cz(3)) {
                Text(c.name).font(UI.headline)
                if !c.desc.isEmpty { Text(c.desc).font(UI.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                if let n = c.note { Text(n).font(UI.caption).foregroundStyle(Pal.orange) }
            }
            Spacer(minLength: cz(8))
            if let r = reg {
                Button("已添加 · 查看") { model.selected = r.key }
            } else {
                Button("添加") {
                    do { let k = try ExternalBots.add(c); addError = ""; model.reload(); model.selected = k }
                    catch { addError = "没加上：" + BotAdmin.reason(error) }
                }
            }
        }
        .padding(cz(10))
        .background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: cz(8)))
    }

    private func load() async {
        loading = true; error = ""
        let r = source == .orca ? await OrcaBots.candidates() : await BuildExt.candidates()
        switch r {
        case .success(let l): items = l
        case .failure(let f): items = []; error = f.message
        }
        loading = false
    }
}

struct ExtDetail: View {
    @ObservedObject private var zoom = ClientZoom.shared
    let key: String
    @ObservedObject var model: BotAdminModel
    @State private var bot: ExtBot? = nil
    @State private var name = ""
    @State private var brief = ""
    @State private var nameError = ""
    @State private var saveError = ""

    var body: some View {
        ScrollView {
            if let b = bot {
                VStack(alignment: .leading, spacing: cz(14)) {
                    HStack {
                        Text(b.name).font(UI.title3.bold()).lineLimit(1).truncationMode(.tail)
                        Badge(text: "外部 · " + b.source.label, fg: Color.purple, bg: Color.purple.opacity(0.12))
                        Spacer()
                        TwoClickButton(title: "移除", confirm: "再点一次移除") {
                            do { try ExternalBots.remove(key); model.reload() } catch { saveError = BotAdmin.reason(error) }
                        }
                    }
                    Text("来自\(b.source == .orca ? " Orca 的 bot" : "灵基 Build 的智能体")「\(b.refName)」。改了就存，助手页签下一轮就用上；移除后\(bossName)和别的 bot 都叫不到它了，Orca / Build 那边不受影响。")
                        .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: cz(4)) {
                        HStack(alignment: .firstTextBaseline) { Text("名字").font(UI.headline); Text("\(bossName)和别的 bot 都按这个名字认它").font(UI.caption).foregroundStyle(.secondary) }
                        TextField("名字", text: Binding(get: { name }, set: { name = $0; save() })).textFieldStyle(ZFieldStyle())
                        if !nameError.isEmpty { Text(nameError).font(UI.caption).foregroundStyle(Pal.red) }
                    }
                    VStack(alignment: .leading, spacing: cz(4)) {
                        HStack(alignment: .firstTextBaseline) { Text("职责").font(UI.headline); Text("\(bossName)按这个决定交不交给它；默认是它那边自己的介绍").font(UI.caption).foregroundStyle(.secondary) }
                        TextField("它负责什么", text: Binding(get: { brief }, set: { brief = $0; save() }), axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: cz(13)))
                            .lineLimit(1...)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, cz(7)).padding(.vertical, cz(5))
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: cz(5)))
                            .overlay(RoundedRectangle(cornerRadius: cz(5)).stroke(Color.gray.opacity(0.35)))
                    }
                    Text(b.source == .orca
                         ? "\(bossName)派活给它时自己判断：接着它上次在做的同一件事，就续在上次那个 Orca 对话里；新的事就新开一个对话。它要主人确认的，\(bossName)会转述给你，你回了再续到同一个对话。"
                         : "每次在本机 Build 里用这个智能体新开一次对话（完全权限）；接着上次的事时，桌宠把前几轮的摘要带上。")
                        .font(UI.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !saveError.isEmpty { Text(saveError).font(UI.caption).foregroundStyle(Pal.red) }
                }
                .padding(UI.pad)
            } else {
                Label("这个外部 bot 已经移除了", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange).padding(UI.pad)
            }
        }
        .onAppear {
            bot = ExternalBots.get(key)
            name = bot?.name ?? ""; brief = bot?.brief ?? ""
        }
    }

    private func save() {
        do {
            nameError = try ExternalBots.update(key, name: name, brief: brief) ?? ""
            saveError = ""
            bot = ExternalBots.get(key)
            if nameError.isEmpty, let i = model.entries.firstIndex(where: { $0.key == key }), model.entries[i].name != name { model.entries[i].name = name }
        } catch { saveError = "没存上：" + BotAdmin.reason(error) }
    }
}
