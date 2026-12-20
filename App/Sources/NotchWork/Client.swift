import SwiftUI

// 客户端各页面。菜单、页面框架和样式在 ClientShell.swift

// MARK: 通用行
struct ConvCard<Ops: View>: View {
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
    var t: String
    var body: some View { Text(t).font(UI.body).foregroundStyle(.secondary).padding(.vertical, cz(4)) }
}

// MARK: 今天
struct TodayView: View {
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
                    ZMenu("合并到…", plain: true) {
                        names.filter { $0 != w }.map { t in ZMenuItem(title: t) { store.mergeWork(w, into: t); nav.work = t } }
                    }.fixedSize().disabled(names.count < 2)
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
                        ZMenu("去掉别名", plain: true, font: UI.meta) { aliases.map { a in ZMenuItem(title: a) { store.removeAlias(w, a) } } }
                            .fixedSize()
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
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    var c: Conv
    var names: [String]
    @State private var asking = false
    @State private var name = ""
    var body: some View {
        ZMenu("归到") {
            names.filter { $0 != c.work }.map { w in ZMenuItem(title: w) { store.move(c.id, to: w) } }
                + [.divider, ZMenuItem(title: "新的工作…") { name = ""; asking = true }]
        }
        .fixedSize()
        .popover(isPresented: $asking) {
            NamePopover(placeholder: "新工作的名字", button: "确定", width: 200, text: $name) {
                store.move(c.id, to: name.trimmingCharacters(in: .whitespaces)); asking = false
            }
        }
    }
}

// MARK: 全部对话
struct AllView: View {
    @ObservedObject private var zoom = ClientZoom.shared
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
                ZPicker(selection: $work, options: [("", "全部工作")] + store.workNames.map { ($0, $0) }).frame(width: cz(190))
                ZPicker(selection: $tool, options: [("", "全部工具")] + tools.map { ($0, $0) }).frame(width: cz(130))
                ZPicker(selection: $nav.whoFilter, options: [("", "谁在动"), ("me", "等我"), ("ai", "AI 在做"), ("stale", "很久没动")]).frame(width: cz(120))
                ZPicker(selection: $size, options: [("", "大小"), ("big", "复杂"), ("small", "小")]).frame(width: cz(90))
                TextField("搜对话", text: $key).textFieldStyle(ZFieldStyle())
            }.controlSize(UI.smallControl).labelsHidden()
            // 自己画的表格：系统表格（Table）的表头字号固定，不跟「字体大小」
            VStack(spacing: 0) {
                ConvGridRow(header: true, c: nil)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(l.enumerated()), id: \.element.id) { i, c in
                            ConvGridRow(header: false, c: c).background(i % 2 == 1 ? Color.primary.opacity(0.035) : Color.clear)
                        }
                        if l.isEmpty { EmptyLine(t: "没有对得上的对话").frame(maxWidth: .infinity).padding(.vertical, cz(12)) }
                    }
                }
            }
            .background(UI.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: UI.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: UI.radius, style: .continuous).stroke(UI.line))
        }.padding(.horizontal, UI.pad).padding(.bottom, UI.pad)
    }
}

/// 「全部对话」表格的一行（header = 表头）。工作、对话、下一步三列平分剩下的宽度，其余列定宽
struct ConvGridRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    var header: Bool
    var c: Conv?
    var body: some View {
        HStack(alignment: .center, spacing: cz(10)) {
            cell("工作", flex: cz(60)) { Text(c?.work ?? "").lineLimit(1) }
            cell("对话", flex: cz(90)) { HStack(spacing: cz(4)) { Text(c?.title ?? "").lineLimit(1); if let c { sizeBadge(c, dark: false) } } }
            cell("工具", width: cz(64)) { Text(c?.tool ?? "").lineLimit(1) }
            cell("谁在动", width: cz(64)) { if let c { whoBadge(c, dark: false) } }
            cell("下一步", flex: cz(60)) { Text((c?.next ?? "").isEmpty ? "—" : c!.next!).lineLimit(1) }
            cell("更新", width: cz(76)) {
                if let c {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.agoText(c)).lineLimit(1)
                        if store.isStale(c) { Text("很久没动").font(UI.caption).foregroundStyle(Pal.red) }
                    }
                }
            }
            cell("", width: cz(150)) {
                if let c {
                    HStack(spacing: cz(6)) { Button("回到对话") { Actions.goBack(c) }.buttonStyle(.link); ReplyLink(c: c); Button("结束") { store.end(c.id) }.buttonStyle(.link) }
                        .fixedSize()
                }
            }
        }
        .padding(.horizontal, cz(10)).padding(.vertical, header ? cz(6) : cz(5))
        .frame(minHeight: header ? 0 : cz(34))
    }
    @ViewBuilder func cell<V: View>(_ title: String, width: CGFloat? = nil, flex: CGFloat? = nil, @ViewBuilder _ v: () -> V) -> some View {
        Group {
            if header { Text(title).font(UI.section).foregroundStyle(.secondary).lineLimit(1) } else { v() }
        }
        .frame(minWidth: flex ?? width, idealWidth: width, maxWidth: width ?? .infinity, alignment: .leading)
    }
}

// MARK: 已结束
struct DoneView: View {
    @ObservedObject private var zoom = ClientZoom.shared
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
    @ObservedObject private var zoom = ClientZoom.shared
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
                ZMenu("改阶段") {
                    [Stage.design, .todo, .dev, .test, .tested].map { s in ZMenuItem(title: s.label, checked: c.stageValue == s) { store.setStage(c.id, s) } }
                        + [.divider, ZMenuItem(title: "不算需求") { store.setStage(c.id, nil) }]
                }.fixedSize()
                Button("回到对话") { Actions.goBack(c) }
            }.controlSize(UI.smallControl)
        }
        .uiCard()
    }
}

// MARK: 备忘
struct NotesView: View {
    @ObservedObject private var zoom = ClientZoom.shared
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
                TextField("搜备忘", text: $key).textFieldStyle(ZFieldStyle()).frame(width: cz(200))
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
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    @AppStorage("showPet") private var showPet = true
    @AppStorage("replyAllowWrite") private var replyWrite = false
    @AppStorage(CrewStore.trustKey) private var crewTrust = true
    @AppStorage(WorkItemJudge.thresholdKey) private var workThreshold = 80
    @State private var boot = Actions.launchAtLogin
    @State private var msg = ""
    var body: some View {
        Form {
            Section("客户端窗口") {
                FontScaleRow()
            }
            Section("桌面小龙") {
                ZPickerRow(label: "多久没动算「很久没动」", selection: $store.staleHours, options: [(2, "2 小时"), (4, "4 小时"), (8, "8 小时"), (24, "1 天")])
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
            YzjSection()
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
    @ObservedObject private var zoom = ClientZoom.shared
    var c: Conv
    @State private var show = false
    var body: some View {
        Button("回复") { show = true }.buttonStyle(.link)
            .popover(isPresented: $show, arrowEdge: .bottom) {
                ReplyPopover(c: c).onAppear { ReplyStore.shared.composing.insert(c.id) }
            }
    }
}

/// 设置页：每晚整合的说明和「现在整理一次」
struct DigestSettingsRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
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

/// 设置页「字体大小」：80%～200% 的滑杆，每格 5%，右边是当前百分比和「恢复默认」。
/// 拖动中整页跟着变（节流），松手才存起来；用键盘方向键改的直接存
struct FontScaleRow: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @State private var v = ClientZoom.shared.pct
    @State private var editing = false
    var body: some View {
        VStack(alignment: .leading, spacing: cz(6)) {
            HStack(spacing: cz(10)) {
                Text("字体大小")
                Text("80%").font(UI.caption).foregroundStyle(.secondary)
                Slider(value: $v, in: ClientScale.minPct...ClientScale.maxPct, step: ClientScale.stepPct) { e in
                    editing = e
                    if !e { zoom.commit(v) }
                }
                .frame(minWidth: cz(200))
                .onChange(of: v) { _, n in if editing { zoom.preview(n) } else { zoom.commit(n) } }
                Text("200%").font(UI.caption).foregroundStyle(.secondary)
                Text("\(Int(v))%").monospacedDigit().fontWeight(.semibold).frame(minWidth: cz(48), alignment: .trailing)
                Button("恢复默认") { v = ClientScale.defaultPct; zoom.commit(v) }
                    .disabled(v == ClientScale.defaultPct)
            }
            Text("客户端里的文字、间距、图标一起放大，拖的时候马上跟着变；默认 \(Int(ClientScale.defaultPct))%。小龙弹窗不受影响。")
                .font(UI.caption).foregroundStyle(.secondary)
        }
    }
}

/// 「全部对话」表格里「回复」弹出的小窗口
struct ReplyPopover: View {
    var c: Conv
    @ObservedObject private var zoom = ClientZoom.shared
    var body: some View {
        VStack(alignment: .leading, spacing: cz(8)) {
            Text(c.title).font(UI.headline).lineLimit(2)
            ReplyArea(c: c, dark: false)
        }.padding(cz(14)).frame(width: cz(380))
    }
}

/// 填一个名字再点确定的小弹窗（新工作、新分组共用）；字号、宽度跟着「字体大小」
struct NamePopover: View {
    var placeholder: String
    var button: String
    var width: CGFloat
    @Binding var text: String
    var action: () -> Void
    @ObservedObject private var zoom = ClientZoom.shared
    var body: some View {
        HStack {
            TextField(placeholder, text: $text).textFieldStyle(ZFieldStyle()).frame(width: cz(width)).onSubmit { if !text.trimmingCharacters(in: .whitespaces).isEmpty { action() } }
            Button(button, action: action).buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(cz(12))
        .font(.system(size: cz(13))).controlSize(UI.control)
    }
}
