import SwiftUI

// MARK: - 客户端「记忆」页：左边分组，右边这一组的记忆；能搜；每条直接改、改了马上存；删前确认；能改分组

struct MemoryView: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    @State private var group: String? = nil
    @State private var key = ""
    @State private var adding = false
    @State private var newGroupName = ""
    @State private var confirmDelete: Memory? = nil
    /// 刚新建的那条：放在最上面并让它获得焦点
    @State private var fresh: String? = nil

    var body: some View {
        let groups = store.memGroups
        let cur = group.flatMap { g in groups.contains { $0.name == g } ? g : nil } ?? groups.first?.name
        let searching = !key.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 0) {
            ClientRail(keys: groups.map(\.name), selection: searching ? nil : cur, select: selectGroup) {
                TextField("搜索记忆", text: $key).textFieldStyle(ZFieldStyle()).padding(.bottom, cz(6))
                ForEach(groups, id: \.name) { g in
                    let count = store.memCount(g.name)
                    ClientRailRow(title: g.name, icon: g.always == true ? "pin.fill" : "folder",
                                  selected: !searching && cur == g.name, select: { selectGroup(g.name) }) {
                        Text("\(count)").font(UI.meta).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .help(g.name + (g.always == true ? " · 每次都带上" : ""))
                    .quoteMenu { ChatQuote(key: "group:" + g.name, kind: "记忆分组", title: g.name, body: "\(count) 条记忆") }
                    .id(g.name)
                }
            } footer: {
                Button { newGroupName = ""; adding = true } label: { Label("新建分组", systemImage: "plus") }
                    .buttonStyle(.borderless).font(UI.callout).foregroundStyle(UI.accent)
                    .popover(isPresented: $adding) {
                        NamePopover(placeholder: "这组记什么主题", button: "新建", width: 200, text: $newGroupName, action: addGroup)
                    }
            }
            Group {
                if searching { results(Store.searchMemories(store.memories, key), groups) }
                else if let g = cur { detail(g, groups) }
                else { Text("还没有记忆。AI 在你说「记住」、纠正它、或同一做法反复出现时会自己记到这里。").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
        }
        .confirmationDialog("删除这条记忆？", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("删除", role: .destructive) { if let m = confirmDelete { _ = try? store.deleteMemory(m.id) } }
        } message: { Text(Store.brief(confirmDelete?.text ?? "", 80)) }
    }

    private func selectGroup(_ name: String) {
        group = name
        key = ""
    }

    func addGroup() {
        if let n = store.addMemGroup(newGroupName) { group = n; key = "" }
        adding = false
    }

    func results(_ l: [Memory], _ groups: [MemGroup]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: cz(8)) {
                Text("找到 \(l.count) 条").font(UI.callout).foregroundStyle(.secondary)
                ForEach(l) { m in MemoryCard(m: m, groups: groups, showGroup: true, onDelete: { confirmDelete = m }).id(m.id + (m.updatedAt ?? "")) }
            }.padding(UI.pad)
        }
    }

    func detail(_ g: String, _ groups: [MemGroup]) -> some View {
        let info = groups.first { $0.name == g }
        let l = store.memories.filter { $0.group == g }
        let ordered = l.filter { $0.id == fresh } + l.filter { $0.id != fresh }
        return ScrollView {
            VStack(alignment: .leading, spacing: cz(8)) {
                GroupHeader(name: g, info: info, count: l.count, onRenamed: { group = $0 })
                NewMemoryField(group: g, onAdded: { fresh = $0 })
                if l.isEmpty {
                    HStack {
                        Text("这组还没有记忆").foregroundStyle(.secondary)
                        Button("删掉这个空分组") { store.dropMemGroup(g); group = nil }.buttonStyle(.link)
                    }
                }
                ForEach(ordered) { m in
                    MemoryCard(m: m, groups: groups, showGroup: false, onDelete: { confirmDelete = m })
                        .id(m.id)
                }
            }.padding(UI.pad)
        }
    }
}

/// 新记一条：写完回车（或点别处）就存进这一组
struct NewMemoryField: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    var group: String
    var onAdded: (String) -> Void
    @State private var text = ""
    @State private var msg = ""
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: cz(4)) {
            TextField("新记一条，写完回车", text: $text).textFieldStyle(ZFieldStyle())
                .focused($focus).onSubmit(save)
                .onChange(of: focus) { if !focus { save() } }
            if !msg.isEmpty { Text(msg).font(UI.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true) }
        }
        .onChange(of: group) { text = ""; msg = "" }
    }
    func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        do {
            let r = try store.addMemory(group: group, text: t, from: "自己记的")
            text = ""; msg = ""; onAdded(r.memory.id)
        } catch let e as MemError {
            // 有相近的：不新增，提示去改那一条（主人自己记的也一样去重）
            if let n = e.near.first { msg = "已经有相近的一条（\(n.group)）：「\(Store.brief(n.text, 60))」，直接改那一条就好" }
            else { msg = e.message }
        } catch {}
    }
}

/// 分组的名字（直接改，回车或离开时保存；改成已有的名字就合并）和「每次都带上」
struct GroupHeader: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    var name: String
    var info: MemGroup?
    var count: Int
    var onRenamed: (String) -> Void
    @State private var text = ""
    @State private var desc = ""
    @FocusState private var nameFocus: Bool
    @FocusState private var descFocus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: cz(6)) {
            HStack(spacing: cz(10)) {
                TextField("分组名", text: $text).font(UI.title3.weight(.semibold)).textFieldStyle(.plain)
                    .focused($nameFocus).onSubmit(commit).frame(maxWidth: cz(320))
                    .onChange(of: nameFocus) { if !nameFocus { commit() } }
                Text("\(count) 条").foregroundStyle(.secondary)
                Spacer()
                Toggle("每次对话都带上", isOn: Binding(get: { info?.always == true }, set: { store.setMemGroupAlways(name, $0) }))
                    .help("开着时，助手的\(bossName)和每个 bot 开始干活前都会先看这一组；适合偏好、规则这类。其余分组要用时才去查。")
            }
            TextField("这组记什么（一句话，AI 归类时看）", text: $desc).textFieldStyle(.plain).foregroundStyle(.secondary)
                .focused($descFocus).onSubmit { store.setMemGroupDesc(name, desc) }
                .onChange(of: descFocus) { if !descFocus { store.setMemGroupDesc(name, desc) } }
            if info?.always == true && count > MemoryPrompt.residentLimit {
                Text("这组超过 \(MemoryPrompt.residentLimit) 条了：每周整合记忆时会把相近的合并，保持精简").font(UI.caption).foregroundStyle(Pal.orange)
            }
        }
        .onAppear { text = name; desc = info?.desc ?? "" }
        .onChange(of: name) { text = name; desc = info?.desc ?? "" }
    }
    func commit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != name else { text = name; return }
        let target = store.memGroups.first { MemText.norm($0.name) == MemText.norm(t) }?.name ?? t
        store.renameMemGroup(name, to: t)
        onRenamed(target)
    }
}

/// 一条记忆：内容和适用场景直接改（停手半秒自动存），分组用菜单改，删除要确认
struct MemoryCard: View {
    @ObservedObject private var zoom = ClientZoom.shared
    @EnvironmentObject var store: Store
    var m: Memory
    var groups: [MemGroup]
    var showGroup: Bool
    var focus = false
    var onDelete: () -> Void
    @State private var text = ""
    @State private var scene = ""
    @State private var saved = ""
    @State private var pending: DispatchWorkItem?
    @State private var newGroup = ""
    @State private var askGroup = false
    @FocusState private var textFocus: Bool

    var body: some View {
        HStack(alignment: .top, spacing: cz(10)) {
            VStack(alignment: .leading, spacing: cz(6)) {
                TextField("内容", text: $text, axis: .vertical).textFieldStyle(.plain).lineLimit(1...20)
                    .focused($textFocus)
                    .onChange(of: text) { schedule() }
                HStack(spacing: cz(4)) {
                    Text("适用场景").font(UI.caption).foregroundStyle(.secondary)
                    TextField("（不写就是一直适用）", text: $scene).textFieldStyle(.plain).font(UI.caption)
                        .onChange(of: scene) { schedule() }
                }
                HStack(spacing: cz(8)) {
                    if showGroup { Text(m.group).font(UI.caption).foregroundStyle(.secondary) }
                    Text([m.from ?? "", String((m.updatedAt ?? m.createdAt ?? "").prefix(10))].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(UI.caption).foregroundStyle(.tertiary)
                    if !saved.isEmpty { Text(saved).font(UI.caption).foregroundStyle(.tertiary) }
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: cz(6)) {
                ZMenu("改分组") {
                    groups.filter { $0.name != m.group }.map { g in ZMenuItem(title: g.name) { move(g.name) } }
                        + [.divider, ZMenuItem(title: "新分组…") { newGroup = ""; askGroup = true }]
                }.fixedSize()
                .popover(isPresented: $askGroup) {
                    NamePopover(placeholder: "新分组的名字", button: "确定", width: 180, text: $newGroup) {
                        if let n = store.addMemGroup(newGroup) { move(n) }; askGroup = false
                    }
                }
                Button("删除", action: onDelete).buttonStyle(.link)
            }
        }
        .uiCard()
        .quoteMenu { ChatQuote(key: "memory:" + m.id, kind: "记忆", title: m.group, body: ChatQuote.clip(text, 1500) + (scene.isEmpty ? "" : "\n适用场景：" + scene)) }
        .onAppear {
            text = m.text; scene = m.scene ?? ""
            if focus { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { textFocus = true } }
        }
        .onDisappear { flush() }
    }

    func schedule() {
        guard text != m.text || scene != (m.scene ?? "") else { return }
        pending?.cancel()
        let w = DispatchWorkItem { flush() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
    func flush() {
        pending?.cancel(); pending = nil
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != m.text || scene != (m.scene ?? "") else { return }
        if (try? store.updateMemory(m.id, text: t, scene: scene, quiet: true)) != nil { saved = "已保存" }
    }
    func move(_ g: String) {
        flush()
        _ = try? store.updateMemory(m.id, group: g, quiet: true)
    }
}

// MARK: - 助手聊天里的「已记住：……」，旁边能撤销

struct AsstMemoryRow: View {
    var m: AsstMsg
    @ObservedObject var a = AssistantStore.shared
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "brain").font(.system(size: FS.iconSmall)).foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.6))
            Text(m.text).font(.system(size: FS.small)).foregroundStyle(Color(white: m.status == "undone" ? 0.45 : 0.75))
                .strikethrough(m.status == "undone").lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 4)
            if m.status == "undone" {
                Text(m.reason ?? "已撤销").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5))
            } else {
                Button { a.undoMemory(m.id) } label: {
                    Text("撤销").font(.system(size: FS.small)).padding(.horizontal, 8).padding(.vertical, 2)
                        .foregroundStyle(Color(white: 0.85)).background(Color(white: 0.2), in: Capsule())
                }.buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4).padding(.horizontal, 12)
    }
}
