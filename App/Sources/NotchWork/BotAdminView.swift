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

    init() { reload() }

    func reload() {
        BotMigrate.run()
        entries = BotAdmin.entries()
        if !entries.contains(where: { $0.key == selected }) { selected = BotAdmin.coordinatorKey }
    }

    func create() {
        do {
            let k = try BotAdmin.create(name: newName)
            newName = ""; newError = ""
            reload(); selected = k
        } catch { newError = BotAdmin.reason(error) }
    }
}

struct BotsView: View {
    /// 一打开就选中的（截图用）
    var initial: String? = nil
    @StateObject private var m = BotAdminModel()
    @State private var creating = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                List(selection: Binding(get: { m.selected }, set: { if let k = $0 { m.selected = k } })) {
                    ForEach(m.entries) { e in row(e).tag(e.key) }
                }
                .listStyle(.sidebar)
                VStack(alignment: .leading, spacing: 4) {
                    if creating {
                        HStack {
                            TextField("新 bot 的名字，回车建好", text: $m.newName)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { m.create(); if m.newError.isEmpty { creating = false } }
                            Button("取消") { creating = false; m.newName = ""; m.newError = "" }
                        }
                        if !m.newError.isEmpty { Text(m.newError).font(.caption).foregroundStyle(Pal.red).fixedSize(horizontal: false, vertical: true) }
                    } else {
                        Button("＋ 新建 bot") { creating = true }
                    }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }
            .frame(width: 230)
            Divider()
            Group {
                if let e = m.entries.first(where: { $0.key == m.selected }) {
                    if let err = e.error { BrokenDetail(entry: e, error: err, model: m) }
                    else if e.kind == .coordinator { CoordinatorDetail(model: m).id("coordinator") }
                    else { BotDetail(key: e.key, model: m).id(e.key) }
                } else {
                    Text("左边选一个").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { m.reload(); if let k = initial { m.selected = k } }
    }

    func row(_ e: BotAdmin.Entry) -> some View {
        HStack(spacing: 6) {
            Image(systemName: e.kind == .coordinator ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                .foregroundStyle(e.kind == .coordinator ? Pal.blue : .secondary)
            Text(e.name).lineLimit(1)
            Spacer()
            if e.error != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange) }
            if BotAdmin.isModified(e.key) { Text("改过").font(.caption2).foregroundStyle(.secondary) }
            switch e.kind {
            case .coordinator: Badge(text: "第一层", fg: Pal.blue, bg: Pal.blue.opacity(0.12))
            case .builtin: Badge(text: "内置", fg: .secondary, bg: Color.gray.opacity(0.15))
            case .custom: Badge(text: "自定义", fg: Pal.green, bg: Pal.green.opacity(0.12))
            }
        }
    }
}

/// 点两下才生效的按钮（删除、恢复默认这类）：第一下变成「再点一次…」，3 秒内再点才做
struct TwoClickButton: View {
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

/// 读不出来、文件名不合法的：写原因，给个在访达里看的入口
struct BrokenDetail: View {
    var entry: BotAdmin.Entry
    var error: String
    @ObservedObject var model: BotAdminModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(entry.name).font(.title3.bold())
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange)
            Text("文件：" + entry.file).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button("在访达中显示") { NSWorkspace.shared.selectFile(entry.file, inFileViewerRootedAtPath: "") }
                Button("重新读一次") { model.reload() }
                if entry.kind != .coordinator && BotAdmin.isModified(entry.key) {
                    TwoClickButton(title: "恢复默认", confirm: "再点一次，改动不要了") { BotAdmin.restore(entry.key); model.reload() }
                }
            }
        }.padding(18)
    }
}

struct BotDetail: View {
    let key: String
    @ObservedObject var model: BotAdminModel
    @State private var doc: BotDoc? = nil
    @State private var loadError = ""
    @State private var fileKey = ""
    @State private var nameError = ""
    @State private var keyError = ""
    @State private var saveError = ""
    @State private var builtin = false
    @State private var modified = false
    /// 有补充（旧说明迁移留下的）才显示这一栏，默认收起
    @State private var hasExtra = false
    @State private var extraOpen = false

    var body: some View {
        ScrollView {
            if let _ = doc {
                form
            } else {
                Label(loadError.isEmpty ? "读取中…" : loadError, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pal.orange).padding(18)
            }
        }
        .onAppear(perform: load)
    }

    private var binding: Binding<BotDoc> { Binding(get: { doc ?? BotDoc(key: key, name: "", brief: "", caps: [], builtin: false, body: "") }, set: { doc = $0; save() }) }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(doc?.name ?? key).font(.title3.bold())
                if builtin { Badge(text: "内置", fg: .secondary, bg: Color.gray.opacity(0.15)) } else { Badge(text: "自定义", fg: Pal.green, bg: Pal.green.opacity(0.12)) }
                if modified { Text("改过，和内置那份不同").font(.caption).foregroundStyle(.secondary) }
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
                .font(.caption).foregroundStyle(.secondary)

            field("名字", hint: "总管和别的 bot 都按这个名字认它") {
                TextField("名字", text: binding.name).textFieldStyle(.roundedBorder)
                if !nameError.isEmpty { err(nameError) }
            }
            field("文件名", hint: builtin ? "内置 bot 的文件名不能改" : "命令里叫它用这个（只能英文字母、数字、- 和 _），回车生效") {
                TextField("文件名", text: $fileKey).textFieldStyle(.roundedBorder).disabled(builtin)
                    .onSubmit(renameKey)
                if !keyError.isEmpty { err(keyError) }
            }
            field("负责的事项", hint: "一两句。总管按这个决定交不交给它，别的 bot 也按这个找它帮忙") {
                TextField("它负责什么", text: binding.brief, axis: .vertical).lineLimit(1...3).textFieldStyle(.roundedBorder)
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
                .font(.caption).foregroundStyle(.secondary)
            if hasExtra {
                DisclosureGroup(isExpanded: $extraOpen) {
                    TextEditor(text: binding.body).font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 160).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("补充").font(.headline)
                        Text("选填。以前的完整说明里你自己写的内容（命令用法以外的）留在这里，会附在它的提示最后").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !saveError.isEmpty { err(saveError) }
        }
        .padding(18)
    }

    func field<C: View>(_ title: String, hint: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) { Text(title).font(.headline); Text(hint).font(.caption).foregroundStyle(.secondary) }
            c()
        }
    }
    func err(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(Pal.red).fixedSize(horizontal: false, vertical: true) }

    func load() {
        do {
            doc = try BotAdmin.doc(key); loadError = ""
        } catch { doc = nil; loadError = BotAdmin.reason(error) }
        fileKey = key
        builtin = BotAdmin.isBuiltin(key)
        modified = BotAdmin.isModified(key)
        hasExtra = !(doc?.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        extraOpen = false
        nameError = ""; keyError = ""; saveError = ""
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

    func renameKey() {
        let k = fileKey.trimmingCharacters(in: .whitespaces)
        guard k != key else { keyError = ""; return }
        do {
            try BotAdmin.rename(key, to: k)
            keyError = ""
            model.reload(); model.selected = k
        } catch { keyError = BotAdmin.reason(error) }
    }
}

struct CoordinatorDetail: View {
    @ObservedObject var model: BotAdminModel
    @State private var text = ""
    @State private var loaded = false
    @State private var error = ""
    @State private var modified = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("总管").font(.title3.bold())
                Badge(text: "第一层", fg: Pal.blue, bg: Pal.blue.opacity(0.12))
                if modified { Text("改过，和内置那份不同").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if modified { TwoClickButton(title: "恢复默认", confirm: "再点一次，改动不要了") { BotAdmin.restore(BotAdmin.coordinatorKey); load(); model.reload() } }
            }
            Label("这里是总管自己的分派规则：按它把主人的话分给 bot（bot 自己的定义在左边各个 bot 里）。分派规则改坏了，所有 bot 都会分不到活或分错；拿不准就点「恢复默认」。",
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Pal.orange).font(.callout)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Pal.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            Text("改了就存，助手页签下一句话起用新说明（总管会换个新会话）；重装桌宠不会盖掉你的修改。{{HELPERS}} 会换成现在的 bot 名单，{{CLI}} 换成桌宠的命令行。")
                .font(.caption).foregroundStyle(.secondary)
            if loaded && !text.contains("{{HELPERS}}") {
                Text("说明里没有 {{HELPERS}}：总管看不到 bot 名单，就不知道能分给谁").font(.caption).foregroundStyle(Pal.red)
            }
            TextEditor(text: Binding(get: { text }, set: { text = $0; save() }))
                .font(.system(size: 12, design: .monospaced))
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.3)))
                .disabled(!loaded)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(Pal.red) }
        }
        .padding(18)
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
