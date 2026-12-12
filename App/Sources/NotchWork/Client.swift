import SwiftUI

enum Page: String, CaseIterable, Identifiable {
    case today = "今天", items = "需求事项", work = "工作", all = "全部对话", done = "已结束", notes = "备忘", actions = "动作追问", questions = "问题库", settings = "设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .today: "sun.max"; case .items: "checklist"; case .work: "square.stack.3d.up"; case .all: "bubble.left.and.bubble.right"
        case .done: "checkmark.circle"; case .notes: "note.text"; case .actions: "play.rectangle.on.rectangle"; case .questions: "book"; case .settings: "gearshape"
        }
    }
}

@MainActor
final class ClientNav: ObservableObject {
    @Published var page: Page = .today
    @Published var work: String? = nil
    @Published var whoFilter = ""   // "", me, ai, stale
    /// 「动作追问」页里正在看的那次执行
    @Published var actionRun: String? = nil
}

struct ClientRoot: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var nav: ClientNav

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { nav.page }, set: { if let p = $0 { nav.page = p } })) {
                ForEach(Page.allCases) { p in
                    HStack {
                        Label(p.rawValue, systemImage: p.icon)
                        Spacer()
                        if let n = count(p) { Text("\(n)").font(.caption).foregroundStyle(.secondary) }
                    }.tag(p)
                }
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch nav.page {
                case .today: TodayView(nav: nav)
                case .work: WorksView(nav: nav)
                case .all: AllView(nav: nav)
                case .done: DoneView()
                case .notes: NotesView()
                case .actions: ActionChatPage(nav: nav)
                case .items: ItemsView()
                case .questions: QuestionsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(nav.page.rawValue)
        }
        .environmentObject(store)
        .frame(minWidth: 860, minHeight: 560)
    }

    func count(_ p: Page) -> Int? {
        switch p {
        case .work: Set(store.open.map { $0.work }).count
        case .all: store.open.count
        case .done: store.done.count
        case .notes: store.notes.count
        case .actions: ActionStore.shared.openChats.count
        case .items: store.items(.test).count
        case .questions: store.data.questions.count
        default: nil
        }
    }
}

// MARK: 通用行
struct ConvCard<Ops: View>: View {
    @EnvironmentObject var store: Store
    var c: Conv
    var showWork = false
    @ViewBuilder var ops: () -> Ops
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                if showWork { Text(c.work).font(.caption).foregroundStyle(.secondary) }
                HStack(spacing: 6) {
                    Badge(text: c.tool, fg: .secondary, bg: Color.gray.opacity(0.15))
                    Text(c.title).font(.body)
                    whoBadge(c, dark: false)
                    if let b = stageBadge(c, dark: false) { b }
                    sizeBadge(c, dark: false)
                }
                if let n = c.next, !n.isEmpty { Text("下一步：" + n).font(.callout).foregroundStyle(.secondary) }
                HStack(spacing: 4) {
                    Text(store.agoText(c))
                    if store.isStale(c) { Text("· 很久没动").foregroundStyle(Pal.red) }
                }.font(.caption).foregroundStyle(.secondary)
                if c.isOpen { ReplyArea(c: c, dark: false).padding(.top, 2) }
            }
            Spacer()
            HStack { if c.isOpen { ReplyButton(c: c, dark: false) }; Button("回到对话") { Actions.goBack(c) }; ops() }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.25)))
    }
}

struct SectionTitle: View {
    var t: String; var sub: String = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(t).font(.headline)
            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
        }.padding(.top, 10)
    }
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
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    stat("\(me.count)", "在等我", Pal.red) { nav.whoFilter = "me"; nav.page = .all }
                    stat("\(stale.count)", "很久没动", .primary) { nav.whoFilter = "stale"; nav.page = .all }
                    stat("\(Set(open.map { $0.work }).count)", "进行中的工作", .primary) { nav.page = .work }
                    stat("\(today.count)", "今天结束", .primary) { nav.page = .done }
                }
                SectionTitle(t: "先处理这些", sub: "等我的对话，最久没动的排前面")
                if me.isEmpty { Text("没有在等你的对话").foregroundStyle(.secondary) }
                ForEach(me) { c in ConvCard(c: c, showWork: true) { Button("结束") { store.end(c.id) } } }
                SectionTitle(t: "AI 在做")
                let ai = open.filter { !$0.waitingMe }
                if ai.isEmpty { Text("没有").foregroundStyle(.secondary) }
                ForEach(ai) { c in ConvCard(c: c, showWork: true) { Button("结束") { store.end(c.id) } } }
            }.padding(18)
        }
    }
    func stat(_ n: String, _ t: String, _ color: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(alignment: .leading, spacing: 2) {
                Text(n).font(.system(size: 26, weight: .semibold)).foregroundStyle(color)
                Text(t).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.25)))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

// MARK: 工作
struct WorksView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var nav: ClientNav
    @State private var renaming = false
    @State private var newName = ""
    @State private var editingDesc = false
    @State private var descText = ""
    var live: [String] {
        var names = store.workNames
        for c in store.data.conversations where !names.contains(c.work) { names.append(c.work) }
        return names.filter { w in store.data.conversations.contains { $0.work == w } }
    }
    var body: some View {
        let names = live
        let cur = nav.work.flatMap { names.contains($0) ? $0 : nil } ?? names.first
        HStack(spacing: 0) {
            List(selection: Binding(get: { cur }, set: { nav.work = $0; renaming = false; editingDesc = false })) {
                ForEach(names, id: \.self) { w in
                    let l = store.open.filter { $0.work == w }
                    let me = l.filter { $0.waitingMe }.count
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w)
                        Text("\(l.count) 个进行中" + (me > 0 ? " · 等我 \(me)" : "")).font(.caption).foregroundStyle(.secondary)
                    }.tag(w)
                }
            }.frame(width: 230)
            Divider()
            if let w = cur { detail(w, names) } else { Text("还没有工作").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
    }
    func detail(_ w: String, _ names: [String]) -> some View {
        let open = store.sorted(store.open.filter { $0.work == w })
        let done = store.done.filter { $0.work == w }
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if renaming {
                        TextField("工作名", text: $newName).frame(width: 260)
                        Button(trimmed != w && names.contains(trimmed) ? "合并" : "保存") {
                            store.renameWork(w, to: trimmed); nav.work = trimmed; renaming = false
                        }
                        .disabled(trimmed.isEmpty)
                        .buttonStyle(.borderedProminent)
                        Button("取消") { renaming = false }
                        if trimmed != w && names.contains(trimmed) {
                            Text("已有这个分组：会把两组的对话合到一起，「\(w)」记成它的别名").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(w).font(.title3.weight(.semibold))
                        Button("改名") { newName = w; renaming = true }.buttonStyle(.link)
                        Menu("合并到…") {
                            ForEach(names.filter { $0 != w }, id: \.self) { t in Button(t) { store.mergeWork(w, into: t); nav.work = t } }
                        }.fixedSize().disabled(names.count < 2)
                        if !open.isEmpty { Button("整件工作结束") { store.endWork(w) }.buttonStyle(.link) }
                    }
                    Spacer()
                }
                descBlock(w)
                SectionTitle(t: "进行中", sub: "\(open.count)")
                if open.isEmpty { Text("没有").foregroundStyle(.secondary) }
                ForEach(open) { c in
                    ConvCard(c: c) {
                        Button("结束") { store.end(c.id) }
                        MoveMenu(c: c, names: names)
                    }
                }
                SectionTitle(t: "已结束", sub: "\(done.count)")
                if done.isEmpty { Text("没有").foregroundStyle(.secondary) }
                ForEach(done) { c in ConvCard(c: c) { Button("重新打开") { store.reopen(c.id) } } }
            }.padding(18)
        }
    }
}

extension WorksView {
    /// 分组说明和别名：AI 登记时按这个挑分组，别名一致就自动归过来
    @ViewBuilder func descBlock(_ w: String) -> some View {
        let work = store.data.works.first { $0.name == w }
        let aliases = work?.aliases ?? []
        VStack(alignment: .leading, spacing: 6) {
            if editingDesc {
                HStack {
                    TextField("这组管什么（一句话）", text: $descText).frame(maxWidth: 420)
                    Button("保存") { store.setWorkDesc(w, descText); editingDesc = false }.buttonStyle(.borderedProminent)
                    Button("取消") { editingDesc = false }
                }
            } else {
                HStack(spacing: 8) {
                    Text("说明：" + ((work?.desc ?? "").isEmpty ? "（还没写，AI 挑分组时看不到）" : work!.desc!)).foregroundStyle(.secondary)
                    Button("编辑说明") { descText = work?.desc ?? ""; editingDesc = true }.buttonStyle(.link)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("别名：" + (aliases.isEmpty ? "（没有）" : aliases.joined(separator: "、"))).font(.caption).foregroundStyle(.secondary)
                if !aliases.isEmpty {
                    Menu("去掉别名") { ForEach(aliases, id: \.self) { a in Button(a) { store.removeAlias(w, a) } } }.fixedSize()
                }
            }
        }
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
                TextField("新工作的名字", text: $name).frame(width: 200)
                Button("确定") { store.move(c.id, to: t); asking = false }.disabled(t.isEmpty).buttonStyle(.borderedProminent)
            }.padding(12)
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("", selection: $work) { Text("全部工作").tag(""); ForEach(store.workNames, id: \.self) { Text($0).tag($0) } }.frame(width: 190)
                Picker("", selection: $tool) { Text("全部工具").tag(""); ForEach(tools, id: \.self) { Text($0).tag($0) } }.frame(width: 130)
                Picker("", selection: $nav.whoFilter) { Text("谁在动").tag(""); Text("等我").tag("me"); Text("AI 在做").tag("ai"); Text("很久没动").tag("stale") }.frame(width: 120)
                Picker("", selection: $size) { Text("大小").tag(""); Text("复杂").tag("big"); Text("小").tag("small") }.frame(width: 90)
                TextField("搜对话", text: $key)
            }
            Table(l) {
                TableColumn("工作") { c in Text(c.work) }
                TableColumn("对话") { c in HStack { Text(c.title); sizeBadge(c, dark: false) } }
                TableColumn("工具") { c in Text(c.tool) }.width(90)
                TableColumn("谁在动") { c in whoBadge(c, dark: false) }.width(70)
                TableColumn("下一步") { c in Text((c.next ?? "").isEmpty ? "—" : c.next!) }
                TableColumn("更新") { c in
                    VStack(alignment: .leading) {
                        Text(store.agoText(c))
                        if store.isStale(c) { Text("很久没动").font(.caption).foregroundStyle(Pal.red) }
                    }
                }.width(80)
                TableColumn("") { c in
                    HStack { Button("回到对话") { Actions.goBack(c) }.buttonStyle(.link); ReplyLink(c: c); Button("结束") { store.end(c.id) }.buttonStyle(.link) }
                }.width(150)
            }
        }.padding(18)
    }
}

// MARK: 已结束
struct DoneView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let done = store.done
        var names = store.workNames
        for c in done where !names.contains(c.work) { names.append(c.work) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if done.isEmpty { Text("还没有结束的对话").foregroundStyle(.secondary) }
                ForEach(names, id: \.self) { w in
                    let l = done.filter { $0.work == w }
                    if !l.isEmpty {
                        SectionTitle(t: w, sub: "\(l.count)")
                        ForEach(l) { c in ConvCard(c: c) { Button("重新打开") { store.reopen(c.id) } } }
                    }
                }
            }.padding(18)
        }
    }
}

// MARK: 需求事项
struct ItemsView: View {
    @EnvironmentObject var store: Store
    @State private var showTested = false

    var body: some View {
        let order: [Stage] = showTested ? [.tested] : [.test, .dev, .todo, .design]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AI 每次回复后按对话里实际做的事判断阶段。判断错了可以在这里改。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $showTested) {
                    Text("进行中").tag(false)
                    Text("已测完 \(store.items(.tested).count)").tag(true)
                }.pickerStyle(.segmented).frame(width: 200).labelsHidden()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if order.allSatisfy({ store.items($0).isEmpty }) { Text("还没有事项").foregroundStyle(.secondary) }
                    ForEach(order) { s in
                        let l = store.items(s)
                        if !l.isEmpty {
                            SectionTitle(t: s.label, sub: "\(l.count)")
                            ForEach(l) { c in card(c) }
                        }
                    }
                }
            }
        }.padding(18)
    }

    func card(_ c: Conv) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let b = stageBadge(c, dark: false) { b }
                    Text(c.item?.isEmpty == false ? c.item! : c.title).font(.body)
                }
                if c.stageValue == .test || c.stageValue == .tested, let t = c.testWhat, !t.isEmpty {
                    Text("要测：" + t).font(.callout)
                }
                HStack(spacing: 6) {
                    Badge(text: c.tool, fg: .secondary, bg: Color.gray.opacity(0.15))
                    Text(c.work + " · " + c.title).lineLimit(1)
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack {
                if c.stageValue == .test { Button("测完了") { store.setStage(c.id, .tested) }.buttonStyle(.borderedProminent) }
                Menu("改阶段") {
                    ForEach([Stage.design, .todo, .dev, .test, .tested]) { s in Button(s.label) { store.setStage(c.id, s) } }
                    Divider()
                    Button("不算需求") { store.setStage(c.id, nil) }
                }.fixedSize()
                Button("回到对话") { Actions.goBack(c) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.25)))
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("＋ 新建备忘") { drafting = true; draftID = nil }.disabled(drafting)
                Text("共 \(store.notes.count) 条，新的在上面；直接改，改了自动保存").font(.callout).foregroundStyle(.secondary)
                Spacer()
                TextField("搜备忘", text: $key).frame(width: 200)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if drafting {
                        ClientNoteCard(noteID: draftID, store: store, onCreated: { draftID = $0 }, onClose: { drafting = false; draftID = nil })
                            .id("draft")
                    }
                    if l.isEmpty && !drafting { Text(key.isEmpty ? "还没有备忘" : "没找到").foregroundStyle(.secondary) }
                    ForEach(l) { n in ClientNoteCard(noteID: n.id, store: store).id(n.id) }
                }
            }
        }.padding(18)
    }
}

// MARK: 问题库
struct QuestionsView: View {
    @EnvironmentObject var store: Store
    @State private var key = ""
    @State private var openID: String? = nil
    @State private var editID: String? = nil
    @State private var draft = ""
    @State private var confirmDelete: Question? = nil
    var body: some View {
        let l = store.data.questions.filter { key.isEmpty || ($0.q + $0.a).localizedCaseInsensitiveContains(key) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("AI 回答问题前会自己来这里找。这里只给你翻看和改。").font(.callout).foregroundStyle(.secondary)
            TextField("搜问题库", text: $key)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if l.isEmpty { Text("没找到").foregroundStyle(.secondary) }
                    ForEach(l) { q in card(q) }
                }
            }
        }
        .padding(18)
        .confirmationDialog("删除这条问题？", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("删除", role: .destructive) { if let q = confirmDelete { store.deleteQuestion(q.id); openID = nil } }
        } message: { Text(confirmDelete?.q ?? "") }
    }
    func card(_ q: Question) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { openID = openID == q.id ? nil : q.id; editID = nil } label: {
                HStack { Text("问：").bold() + Text(q.q); Spacer() }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if openID == q.id {
                VStack(alignment: .leading, spacing: 6) {
                    if editID == q.id {
                        TextEditor(text: $draft).frame(minHeight: 70).border(Color.gray.opacity(0.3))
                        HStack {
                            Button("保存") { store.editAnswer(q.id, draft.trimmingCharacters(in: .whitespacesAndNewlines)); editID = nil }
                                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(.borderedProminent)
                            Button("取消") { editID = nil }
                        }
                    } else {
                        Text("结论：").bold() + Text(q.a)
                    }
                    Text("出处：" + (q.from ?? "")).font(.caption).foregroundStyle(.secondary)
                    if editID != q.id {
                        HStack { Button("改结论") { draft = q.a; editID = q.id }; Button("删除") { confirmDelete = q } }
                    }
                }
                .padding(10).background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text(q.a).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.25)))
    }
}

// MARK: 设置
struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage("showPet") private var showPet = true
    @AppStorage("replyAllowWrite") private var replyWrite = false
    @State private var rules: [Actions.RuleTarget] = []
    @State private var boot = Actions.launchAtLogin
    @State private var msg = ""
    var body: some View {
        Form {
            Section("接入的工具（登记规则写在各工具的全局规则里）") {
                ForEach(rules) { r in
                    HStack {
                        VStack(alignment: .leading) { Text(r.name); Text(r.path).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if !r.parentExists { Text("本机没装这个工具").font(.caption).foregroundStyle(.secondary) }
                        else if r.installed {
                            Badge(text: "已装好", fg: Pal.green, bg: Pal.green.opacity(0.12))
                            Button("更新规则") { msg = Actions.installRule(r.name); reload() }
                        } else {
                            Badge(text: "没装", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                            Button("装上") { msg = Actions.installRule(r.name); reload() }.buttonStyle(.borderedProminent)
                        }
                    }
                }
                if !msg.isEmpty { Text(msg.trimmingCharacters(in: .whitespacesAndNewlines)).font(.caption).foregroundStyle(.secondary) }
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
            }
            Section("对话回复") {
                Toggle("后台回复允许改文件和跑命令", isOn: $replyWrite)
                Text(replyWrite ? "现在：Kiro 对话的后台回复可以改文件、跑命令，请只在信得过这条对话时用。"
                                : "现在：Kiro 对话的后台回复只能读文件和搜索。Orca 对话是发到原聊天，不受这个开关影响。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("AI 能力（调本机的命令行，只读）") {
                ForEach(AITool.allCases) { t in AIToolRow(tool: t) }
            }
            Section("每晚整合（23:00，用 Kiro 只读整理）") {
                DigestSettingsRow()
            }
            Section("数据") {
                HStack {
                    VStack(alignment: .leading) { Text("数据文件"); Text(Paths.data).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button("在访达中显示") { Actions.revealData() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { reload() }
    }
    func reload() { rules = Actions.ruleStatus() }
}

/// 设置页：看某个 AI 命令行能不能用，点「试一下」真跑一句
struct AIToolRow: View {
    var tool: AITool
    @State private var result = ""
    @State private var running = false
    var body: some View {
        let missing = AI.check(tool)
        HStack {
            VStack(alignment: .leading) {
                Text(tool.rawValue)
                if !result.isEmpty { Text(result).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer()
            if let m = missing {
                Badge(text: "没装", fg: Pal.orange, bg: Pal.orange.opacity(0.12)).help(m)
            } else {
                Badge(text: "找到了", fg: Pal.green, bg: Pal.green.opacity(0.12))
                Button(running ? "在跑…" : "试一下") {
                    running = true; result = ""
                    let start = Date()
                    Task {
                        let r = await AI.run(tool, "只回复 OK 两个字母，不要做别的", timeout: 90)
                        let s = Int(Date().timeIntervalSince(start))
                        switch r {
                        case .success(let t): result = "能用，\(s) 秒，回答：\(t)"
                        case .failure(let e): result = e.msg
                        }
                        running = false
                    }
                }.disabled(running)
            }
        }
    }
}

/// 表格里的「回复」：点开一个小窗口，里面就是卡片上的回复区
struct ReplyLink: View {
    var c: Conv
    @State private var show = false
    var body: some View {
        Button("回复") { show = true }.buttonStyle(.link)
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(c.title).font(.headline).lineLimit(2)
                    ReplyArea(c: c, dark: false)
                }.padding(14).frame(width: 380)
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
            VStack(alignment: .leading, spacing: 2) {
                Text("每晚 23:00 把同一需求的对话和待测项合成一条；没有变化就跳过，不调 AI")
                Text(msg.isEmpty ? (engine.note.isEmpty ? "还没整理过" : engine.note) : msg).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if engine.running { ProgressView().controlSize(.small) }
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
