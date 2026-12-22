import SwiftUI

// 客户端各页面。菜单、页面框架和样式在 ClientShell.swift

// MARK: 通用行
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

struct ClientEmptyState: View {
    @ObservedObject private var zoom = ClientZoom.shared
    let icon: String
    let title: String
    var hint = ""
    var body: some View {
        VStack(spacing: cz(8)) {
            Image(systemName: icon)
                .font(.system(size: cz(24), weight: .medium))
                .foregroundStyle(UI.accent)
                .frame(width: cz(56), height: cz(56))
                .background(UI.accent.opacity(0.09), in: Circle())
                .padding(.bottom, cz(4))
            Text(title).font(UI.section)
            if !hint.isEmpty { Text(hint).font(UI.callout).foregroundStyle(.secondary) }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, cz(40))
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
                    if l.isEmpty && !drafting { ClientEmptyState(icon: "note.text", title: key.isEmpty ? "还没有备忘" : "没找到匹配的备忘") }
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
            Section("定时任务") {
                DailyTaskSettings()
            }
            YzjSection()
            DefaultAISection()
            ExternalToolsSection()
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
