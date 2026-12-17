import SwiftUI

// 客户端各页面。菜单、页面框架和样式在 ClientShell.swift

// MARK: 通用行
struct ConvCard<Ops: View>: View {
    @EnvironmentObject var store: Store
    var c: Conv
    var showWork = false
    @ViewBuilder var ops: () -> Ops
    var body: some View {
        HStack(alignment: .top, spacing: cz(12)) {
            VStack(alignment: .leading, spacing: cz(5)) {
                HStack(spacing: cz(6)) {
                    whoBadge(c, dark: false)
                    if let b = stageBadge(c, dark: false) { b }
                    Text(c.title).font(.system(size: cz(13), weight: .medium)).lineLimit(2)
                }
                if let n = c.next, !n.isEmpty { Text("下一步：" + n).font(UI.body).foregroundStyle(.secondary).lineLimit(3) }
                HStack(spacing: cz(6)) {
                    if showWork { Text(c.work) ; Text("·") }
                    Text(c.tool); Text("·")
                    sizeText
                    Text("·")
                    Text(store.agoText(c))
                    if store.isStale(c) { Text("· 很久没动").foregroundStyle(Pal.red) }
                }.font(UI.meta).foregroundStyle(.tertiary)
                if c.isOpen { ReplyArea(c: c, dark: false).padding(.top, cz(2)) }
            }
            Spacer(minLength: cz(8))
            HStack(spacing: cz(6)) { if c.isOpen { ReplyButton(c: c, dark: false) }; Button("回到对话") { Actions.goBack(c) }; ops() }
                .controlSize(UI.smallControl)
        }
        .uiCard()
    }
    var sizeText: Text { Text(c.isBig ? "复杂" : "小事") }
}

struct SectionTitle: View {
    var t: String; var sub: String = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: cz(6)) {
            Text(t).font(UI.section)
            if !sub.isEmpty { Text(sub).font(UI.meta).foregroundStyle(.secondary) }
        }.padding(.top, cz(8))
    }
}

/// 空状态：一行灰字
struct EmptyLine: View {
    var t: String
    var body: some View { Text(t).font(UI.body).foregroundStyle(.secondary).padding(.vertical, cz(4)) }
}

// MARK: 今天
struct TodayView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var nav: ClientNav
    var body: some View {
        let open = store.open
        let me = open.filter { $0.waitingMe }.sorted { store.minutesAgo($0) > store.minutesAgo($1) }
        let stale = open.filter { store.isStale($0) }
        let today = store.done.filter { c in parseDate(c.doneAt).map { Calendar.current.isDateInToday($0) } ?? false }
        let ai = open.filter { !$0.waitingMe }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: UI.row) {
                HStack(spacing: UI.gap) {
                    stat("\(me.count)", "在等我", Pal.red) { nav.whoFilter = "me"; nav.page = .all }
                    stat("\(stale.count)", "很久没动", .primary) { nav.whoFilter = "stale"; nav.page = .all }
                    stat("\(Set(open.map { $0.work }).count)", "进行中的工作", .primary) { nav.page = .work }
                    stat("\(today.count)", "今天结束", .primary) { nav.page = .done }
                }.padding(.bottom, cz(4))
                SectionTitle(t: "先处理这些", sub: "等我的对话，最久没动的排前面")
                if me.isEmpty { EmptyLine(t: "没有在等你的对话") }
                ForEach(me) { c in ConvCard(c: c, showWork: true) { Button("结束") { store.end(c.id) } } }
                SectionTitle(t: "AI 在做", sub: "\(ai.count)")
                if ai.isEmpty { EmptyLine(t: "没有") }
                ForEach(ai) { c in ConvCard(c: c, showWork: true) { Button("结束") { store.end(c.id) } } }
            }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
        }
    }
    func stat(_ n: String, _ t: String, _ color: Color, _ act: @escaping () -> Void) -> some View {
        StatTile(n: n, t: t, color: color, act: act)
    }
}

struct StatTile: View {
    var n: String; var t: String; var color: Color; var act: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            VStack(alignment: .leading, spacing: cz(2)) {
                Text(n).font(.system(size: cz(22), weight: .semibold)).monospacedDigit().foregroundStyle(color)
                Text(t).font(UI.meta).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .uiCard()
            .overlay(RoundedRectangle(cornerRadius: UI.radius).stroke(hover ? UI.accent.opacity(0.4) : .clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

// MARK: 工作
struct WorksView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var nav: ClientNav
    var live: [String] {
        var names = store.workNames
        for c in store.data.conversations where !names.contains(c.work) { names.append(c.work) }
        return names.filter { w in store.data.conversations.contains { $0.work == w } }
    }
    var body: some View {
        let names = live
        let cur = nav.work.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        HStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: cz(2)) {
                    ForEach(names, id: \.self) { w in
                        let l = store.open.filter { $0.work == w }
                        let me = l.filter { $0.waitingMe }.count
                        ListPick(on: w == cur) { nav.work = w } label: {
                            VStack(alignment: .leading, spacing: cz(2)) {
                                Text(w).font(.system(size: cz(13), weight: w == cur ? .semibold : .regular)).lineLimit(1)
                                Text("\(l.count) 个进行中" + (me > 0 ? " · 等我 \(me)" : "")).font(UI.meta).foregroundStyle(me > 0 ? Pal.red : .secondary)
                            }
                        }
                    }
                }.padding(.horizontal, cz(10)).padding(.vertical, cz(4))
            }.frame(width: cz(220))
            Divider()
            if let w = cur { WorkDetail(w: w, names: names, nav: nav).id(w) } else { EmptyLine(t: "还没有工作").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }
}

/// 列表里可点选的一行（工作、记忆分组等共用）
struct ListPick<L: View>: View {
    var on: Bool
    var act: () -> Void
    @ViewBuilder var label: () -> L
    @State private var hover = false
    var body: some View {
        Button(action: act) {
            label().frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, cz(10)).padding(.vertical, cz(7))
                .background(on ? UI.accent.opacity(0.12) : (hover ? UI.hover : .clear), in: RoundedRectangle(cornerRadius: cz(8), style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// 一个工作的详情：名字和说明直接改（名字回车或点别处生效，说明边打边存），下面是这组的对话
struct WorkDetail: View {
    @EnvironmentObject var store: Store
    var w: String
    var names: [String]
    @ObservedObject var nav: ClientNav
    @State private var name = ""
    @State private var desc = ""
    @State private var descSave: Task<Void, Never>? = nil
    @FocusState private var nameFocus: Bool

    var body: some View {
        let open = store.sorted(store.open.filter { $0.work == w })
        let done = store.done.filter { $0.work == w }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let merging = trimmed != w && names.contains(trimmed)
        let aliases = store.data.works.first { $0.name == w }?.aliases ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: UI.row) {
                HStack(spacing: cz(10)) {
                    TextField("工作名", text: $name).textFieldStyle(.plain).font(.system(size: cz(17), weight: .semibold))
                        .focused($nameFocus)
                        .onSubmit(commitName)
                        .onChange(of: nameFocus) { _, f in if !f { commitName() } }
                    Menu("合并到…") {
                        ForEach(names.filter { $0 != w }, id: \.self) { t in Button(t) { store.mergeWork(w, into: t); nav.work = t } }
                    }.menuStyle(.borderlessButton).fixedSize().disabled(names.count < 2)
                    if !open.isEmpty { Button("整件工作结束") { store.endWork(w) }.buttonStyle(.link) }
                }
                if merging {
                    Text("已有这个分组：回车后两组的对话合到一起，「\(w)」记成它的别名").font(UI.meta).foregroundStyle(Pal.orange)
                }
                TextField("这组管什么（一句话，AI 挑分组时看这个）", text: $desc, axis: .vertical)
                    .textFieldStyle(.plain).font(UI.body).foregroundStyle(.secondary)
                    .onChange(of: desc) { _, v in scheduleDesc(v) }
                HStack(alignment: .firstTextBaseline, spacing: cz(8)) {
                    Text("别名：" + (aliases.isEmpty ? "没有" : aliases.joined(separator: "、"))).font(UI.meta).foregroundStyle(.secondary)
                    if !aliases.isEmpty {
                        Menu("去掉别名") { ForEach(aliases, id: \.self) { a in Button(a) { store.removeAlias(w, a) } } }
                            .menuStyle(.borderlessButton).fixedSize().font(UI.meta)
                    }
                }
                SectionTitle(t: "进行中", sub: "\(open.count)")
                if open.isEmpty { EmptyLine(t: "没有") }
                ForEach(open) { c in
                    ConvCard(c: c) {
                        Button("结束") { store.end(c.id) }
                        MoveMenu(c: c, names: names)
                    }
                }
                SectionTitle(t: "已结束", sub: "\(done.count)")
                if done.isEmpty { EmptyLine(t: "没有") }
                ForEach(done) { c in ConvCard(c: c) { Button("重新打开") { store.reopen(c.id) } } }
            }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad).padding(.top, cz(4))
        }
        .onAppear { name = w; desc = store.data.works.first { $0.name == w }?.desc ?? "" }
        .onDisappear { flushDesc() }
    }

    func commitName() {
        let t = name.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != w else { name = w; return }
        flushDesc()
        store.renameWork(w, to: t); nav.work = t
    }
    func scheduleDesc(_ v: String) {
        descSave?.cancel()
        descSave = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { saveDesc(v) }
        }
    }
    func flushDesc() { if descSave != nil { descSave?.cancel(); descSave = nil; saveDesc(desc) } }
    func saveDesc(_ v: String) {
        descSave = nil
        let cur = store.data.works.first { $0.name == w }?.desc ?? ""
        if v.trimmingCharacters(in: .whitespacesAndNewlines) != cur { store.setWorkDesc(w, v) }
    }
}

struct MoveMenu: View {
    @EnvironmentObject var store: Store
    var c: Conv
    var names: [String]
    @State private var asking = false
    @State private var name = ""
    var body: some View {
        Menu("归到") {
            ForEach(names.filter { $0 != c.work }, id: \.self) { w in Button(w) { store.move(c.id, to: w) } }
            Divider()
            Button("新的工作…") { name = ""; asking = true }
        }
        .fixedSize()
        .popover(isPresented: $asking) {
            let t = name.trimmingCharacters(in: .whitespaces)
            HStack {
                TextField("新工作的名字", text: $name).frame(width: cz(200))
                Button("确定") { store.move(c.id, to: t); asking = false }.disabled(t.isEmpty).buttonStyle(.borderedProminent)
            }.padding(cz(12))
        }
    }
}

// MARK: 全部对话
struct AllView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var nav: ClientNav
    @State private var work = ""
    @State private var tool = ""
    @State private var size = ""
    @State private var key = ""
    var body: some View {
        var l = store.sorted(store.open)
        if !work.isEmpty { l = l.filter { $0.work == work } }
        if !tool.isEmpty { l = l.filter { $0.tool == tool } }
        switch nav.whoFilter {
        case "stale": l = l.filter { store.isStale($0) }
        case "me": l = l.filter { $0.waitingMe }
        case "ai": l = l.filter { !$0.waitingMe }
        default: break
        }
        if !size.isEmpty { l = l.filter { $0.size == size } }
        if !key.isEmpty { l = l.filter { ($0.title + ($0.next ?? "") + $0.work).localizedCaseInsensitiveContains(key) } }
        let tools = Array(Set(store.data.conversations.map { $0.tool })).sorted()
        return VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: cz(8)) {
                Picker("", selection: $work) { Text("全部工作").tag(""); ForEach(store.workNames, id: \.self) { Text($0).tag($0) } }.frame(width: cz(190))
                Picker("", selection: $tool) { Text("全部工具").tag(""); ForEach(tools, id: \.self) { Text($0).tag($0) } }.frame(width: cz(130))
                Picker("", selection: $nav.whoFilter) { Text("谁在动").tag(""); Text("等我").tag("me"); Text("AI 在做").tag("ai"); Text("很久没动").tag("stale") }.frame(width: cz(120))
                Picker("", selection: $size) { Text("大小").tag(""); Text("复杂").tag("big"); Text("小").tag("small") }.frame(width: cz(90))
                TextField("搜对话", text: $key).textFieldStyle(.roundedBorder)
            }.controlSize(UI.smallControl).labelsHidden()
            Table(l) {
                TableColumn("工作") { c in Text(c.work) }.width(min: cz(60), ideal: cz(60))
                TableColumn("对话") { c in HStack { Text(c.title); sizeBadge(c, dark: false) } }.width(min: cz(80), ideal: cz(80))
                TableColumn("工具") { c in Text(c.tool) }.width(cz(60))
                TableColumn("谁在动") { c in whoBadge(c, dark: false) }.width(cz(64))
                TableColumn("下一步") { c in Text((c.next ?? "").isEmpty ? "—" : c.next!) }.width(min: cz(60), ideal: cz(60))
                TableColumn("更新") { c in
                    VStack(alignment: .leading) {
                        Text(store.agoText(c))
                        if store.isStale(c) { Text("很久没动").font(UI.caption).foregroundStyle(Pal.red) }
                    }
                }.width(cz(72))
                TableColumn("") { c in
                    HStack { Button("回到对话") { Actions.goBack(c) }.buttonStyle(.link); ReplyLink(c: c); Button("结束") { store.end(c.id) }.buttonStyle(.link) }
                }.width(cz(140))
            }
            .clipShape(RoundedRectangle(cornerRadius: UI.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UI.radius, style: .continuous).stroke(UI.line))
        }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
    }
}

// MARK: 已结束
struct DoneView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let done = store.done
        var names = store.workNames
        for c in done where !names.contains(c.work) { names.append(c.work) }
        // 按工作分好组再交给懒加载列表：只画屏幕上看得到的那几张卡片
        let groups = names.compactMap { w -> (String, [Conv])? in
            let l = done.filter { $0.work == w }
            return l.isEmpty ? nil : (w, l)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: UI.row, pinnedViews: [.sectionHeaders]) {
                if done.isEmpty { EmptyLine(t: "还没有结束的对话") }
                ForEach(groups, id: \.0) { w, l in
                    Section {
                        ForEach(l) { c in ConvCard(c: c) { Button("重新打开") { store.reopen(c.id) } } }
                    } header: {
                        SectionTitle(t: w, sub: "\(l.count)").frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, cz(4)).background(Color(nsColor: .windowBackgroundColor))
                    }
                }
            }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
        }
    }
}

// MARK: 需求事项
struct ItemsView: View {
    @EnvironmentObject var store: Store
    @State private var showTested = false

    var body: some View {
        let order: [Stage] = showTested ? [.tested] : [.test, .dev, .todo, .design]
        return VStack(alignment: .leading, spacing: UI.gap) {
            HStack {
                SegTabs(items: [(false, "进行中"), (true, "已测完 \(store.items(.tested).count)")], selection: $showTested)
                Text("AI 每次回复后按对话里实际做的事判断阶段，判断错了在这里改").font(UI.meta).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal, UI.pad)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: UI.row) {
                    if order.allSatisfy({ store.items($0).isEmpty }) { EmptyLine(t: "还没有事项") }
                    ForEach(order) { s in
                        let l = store.items(s)
                        if !l.isEmpty {
                            SectionTitle(t: s.label, sub: "\(l.count)")
                            ForEach(l) { c in card(c) }
                        }
                    }
                }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
            }
        }
    }

    func card(_ c: Conv) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: cz(4)) {
                HStack(spacing: cz(6)) {
                    if let b = stageBadge(c, dark: false) { b }
                    Text(c.item?.isEmpty == false ? c.item! : c.title).font(.system(size: cz(13), weight: .medium))
                }
                if c.stageValue == .test || c.stageValue == .tested, let t = c.testWhat, !t.isEmpty {
                    Text("要测：" + t).font(UI.body)
                }
                Text(c.tool + " · " + c.work + " · " + c.title).lineLimit(1).font(UI.meta).foregroundStyle(.tertiary)
            }
            Spacer(minLength: cz(8))
            HStack(spacing: cz(6)) {
                if c.stageValue == .test { Button("测完了") { store.setStage(c.id, .tested) }.buttonStyle(.borderedProminent) }
                Menu("改阶段") {
                    ForEach([Stage.design, .todo, .dev, .test, .tested]) { s in Button(s.label) { store.setStage(c.id, s) } }
                    Divider()
                    Button("不算需求") { store.setStage(c.id, nil) }
                }.fixedSize()
                Button("回到对话") { Actions.goBack(c) }
            }.controlSize(UI.smallControl)
        }
        .uiCard()
    }
}

// MARK: 备忘
struct NotesView: View {
    @EnvironmentObject var store: Store
    @State private var key = ""
    /// 正在新建的那一条：drafting 表示卡片开着，draftID 是它第一次有内容后记下的编号
    @State private var drafting = false
    @State private var draftID: String? = nil

    var body: some View {
        let l = store.notes.filter { $0.id != draftID && (key.isEmpty || NoteMD.plain($0.text).localizedCaseInsensitiveContains(key)) }
        return VStack(alignment: .leading, spacing: UI.gap) {
            HStack(spacing: cz(10)) {
                Button("＋ 新建备忘") { drafting = true; draftID = nil }.disabled(drafting)
                Text("共 \(store.notes.count) 条，新的在上面；直接改，自动保存").font(UI.meta).foregroundStyle(.secondary)
                Spacer()
                TextField("搜备忘", text: $key).textFieldStyle(.roundedBorder).frame(width: cz(200))
            }.controlSize(UI.smallControl).padding(.horizontal, UI.pad)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: UI.row) {
                    if drafting {
                        ClientNoteCard(noteID: draftID, store: store, onCreated: { draftID = $0 }, onClose: { drafting = false; draftID = nil })
                            .id("draft")
                    }
                    if l.isEmpty && !drafting { EmptyLine(t: key.isEmpty ? "还没有备忘" : "没找到") }
                    ForEach(l) { n in ClientNoteCard(noteID: n.id, store: store).id(n.id) }
                }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
            }
        }
    }
}

// MARK: 设置
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage("showPet") private var showPet = true
    @AppStorage("replyAllowWrite") private var replyWrite = false
    @AppStorage(CrewStore.trustKey) private var crewTrust = true
    @AppStorage(WorkItemJudge.thresholdKey) private var workThreshold = 80
    @AppStorage(ClientScale.key) private var scale = ClientScale.fallback.rawValue
    @State private var boot = Actions.launchAtLogin
    @State private var msg = ""
    var body: some View {
        Form {
            Section("客户端窗口") {
                Picker("字体大小", selection: $scale) {
                    ForEach(ClientScale.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).fixedSize()
                Text("客户端里的文字、间距、图标一起放大，选了马上生效；小龙弹窗不受影响。").font(UI.caption).foregroundStyle(.secondary)
            }
            Section("桌面小龙") {
                Picker("多久没动算「很久没动」", selection: $store.staleHours) {
                    Text("2 小时").tag(2); Text("4 小时").tag(4); Text("8 小时").tag(8); Text("1 天").tag(24)
                }
                Toggle("在桌面上显示小龙", isOn: $showPet)
                    .onChange(of: showPet) { NotificationCenter.default.post(name: .petVisibilityChanged, object: nil) }
                Button("把小龙放回屏幕右下角") { NotificationCenter.default.post(name: .petResetPosition, object: nil) }
                Toggle("开机自动启动", isOn: Binding(get: { boot }, set: { v in
                    if let err = Actions.setLaunchAtLogin(v) { msg = "开机启动没设成：" + err }
                    boot = Actions.launchAtLogin
                }))
                if !msg.isEmpty { Text(msg).font(UI.caption).foregroundStyle(Pal.orange) }
            }
            Section("对话回复") {
                Toggle("后台回复允许改文件和跑命令", isOn: $replyWrite)
                Text(replyWrite ? "现在：Kiro 对话的后台回复可以改文件、跑命令，请只在信得过这条对话时用。"
                                : "现在：Kiro 对话的后台回复只能读文件和搜索。Orca 对话是发到原聊天，不受这个开关影响。")
                    .font(UI.caption).foregroundStyle(.secondary)
            }
            Section("Kiro Crew") {
                Toggle("桌宠新开的 Kiro Crew 会话自动批准工具调用", isOn: $crewTrust)
                Text(crewTrust ? "现在：桌宠里新开的会话，工具调用自动批准（Kiro Crew 会留审计记录）。"
                               : "现在：桌宠里新开的会话，遇到工具调用要批准时，这一轮会停下，卡片上提示你去 Kiro Crew 批准。")
                    .font(UI.caption).foregroundStyle(.secondary)
                Text("接着已有会话说话时，沿用那个会话自己在 Kiro Crew 里的审批设置，不受这个开关影响。")
                    .font(UI.caption).foregroundStyle(.secondary)
                if !CrewCLI.installed { Text(CrewCLI.notInstalled).font(UI.caption).foregroundStyle(Pal.orange) }
            }
            Section("工作项") {
                Stepper("一键执行阈值：\(workThreshold) 分", value: $workThreshold, in: 0...100, step: 5)
                Text("工作项 bot 给每条没做完的工作项打信心分（AI 能不能直接做完并验证通过，满分 100）。达到这个分数的，在小龙面板「工作项」里点开就能一键执行；没达到的显示要补哪些信息。")
                    .font(UI.caption).foregroundStyle(.secondary)
            }
            DefaultAISection()
            ExternalToolsSection()
            Section("每晚整合（23:00，用默认 AI 只读整理）") {
                DigestSettingsRow()
            }
            Section("数据") {
                HStack {
                    Text("对话、备忘、记忆都存在本机")
                    Spacer()
                    Button("在访达中显示") { Actions.revealData() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// 表格里的「回复」：点开一个小窗口，里面就是卡片上的回复区
struct ReplyLink: View {
    var c: Conv
    @State private var show = false
    var body: some View {
        Button("回复") { show = true }.buttonStyle(.link)
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: cz(8)) {
                    Text(c.title).font(UI.headline).lineLimit(2)
                    ReplyArea(c: c, dark: false)
                }.padding(cz(14)).frame(width: cz(380))
                .onAppear { ReplyStore.shared.composing.insert(c.id) }
            }
    }
}

/// 设置页：每晚整合的说明和「现在整理一次」
struct DigestSettingsRow: View {
    @ObservedObject var engine = DigestEngine.shared
    @State private var msg = ""
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: cz(2)) {
                Text("每晚 23:00 把同一需求的对话和待测项合成一条；没有变化就跳过，不调 AI")
                Text("记忆每 7 天整合一次（相近的合并）" + (engine.memNext.map { "，下次约 " + dayFmt.string(from: $0) } ?? "")).font(UI.caption).foregroundStyle(.secondary)
                Text(msg.isEmpty ? (engine.note.isEmpty ? "还没整理过" : engine.note) : msg).font(UI.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if engine.running { ProgressView().controlSize(UI.smallControl) }
            Button("现在整理一次") {
                msg = "整理中…"
                Task {
                    let r = await engine.run(manual: true)
                    switch r {
                    case .skipped(let s): msg = s
                    case .failed(let s): msg = "没整理成：" + s + "（什么都没改）"
                    case .done(let rec): msg = "整理好了：收起 \(rec.collapsed.count) 个对话，合并 \(rec.merged.count) 条待测。在小龙面板「对话」里看「今晚小结」"
                    }
                }
            }.disabled(engine.running)
        }
    }
}
