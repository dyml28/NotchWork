import AppKit
import SwiftUI

private let crewPurple = Color(red: 0.49, green: 0.36, blue: 0.96)
private let crewGreen = Color(red: 0.5, green: 0.85, blue: 0.65)
private let crewOrange = Color(red: 1, green: 0.75, blue: 0.4)
private let crewRed = Color(red: 1, green: 0.6, blue: 0.6)
private let crewBlue = Color(red: 0.56, green: 0.69, blue: 1)

/// 对话页签顶上的入口：在 Kiro Crew 开会话（有在跑的显示个数）
struct CrewEntry: View {
    var open: () -> Void
    @ObservedObject var crew = CrewStore.shared
    var body: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                Image(systemName: "plus.bubble").font(.system(size: FS.iconSmall))
                Text("Kiro Crew")
                if crew.runningCount > 0 { CountBadge(n: crew.runningCount) }
            }.fixedSize()
            .font(.system(size: FS.small)).padding(.horizontal, 10).padding(.vertical, 3)
            .foregroundStyle(Color(white: 0.8)).background(Color(white: 0.12), in: Capsule())
        }.buttonStyle(.plain).help("在 Kiro Crew 开一个会话：后台跑，过程和结果在这里看，之后还能接着说")
    }
}

/// 点开后的整页：上面填要办的事和项目目录，下面是桌宠开过的会话
struct CrewPage: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var crew = CrewStore.shared
    @AppStorage("crewLastDir") private var dir = ""
    @AppStorage(CrewStore.trustKey) private var trust = true
    @State private var task = ""
    @State private var msg = ""
    var installed: Bool = CrewCLI.installed
    var recent: [String] = CrewCLI.recentProjects()

    func close() { withAnimation(.easeOut(duration: 0.15)) { model.detail = nil } }

    var body: some View {
        ZStack {
            Button { close() } label: { Color.black.opacity(0.94).contentShape(Rectangle()) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "plus.bubble")
                    Text("在 Kiro Crew 开会话").font(.system(size: FS.title, weight: .semibold))
                    Spacer()
                    pill("打开 Kiro Crew") { CrewCLI.open("") }
                    pill("关闭") { close() }.help("关闭（Esc）")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        form
                        if !crew.runs.isEmpty {
                            Text("桌宠开过的会话").font(.system(size: FS.title, weight: .semibold)).padding(.top, 4)
                            ForEach(crew.runs) { r in CrewRunCard(run: r) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(red: 0.10, green: 0.10, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
            .padding(14).padding(.top, 4)
            .foregroundStyle(.white)
        }
    }

    var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !installed {
                Text(CrewCLI.notInstalled).font(.system(size: FS.body)).foregroundStyle(crewOrange).fixedSize(horizontal: false, vertical: true)
            }
            Text("要办的事").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
            ZStack(alignment: .topLeading) {
                ReplyTextField(text: $task, dark: true, onSubmit: submit, onAttach: { _ in })
                    .frame(height: 76)
                    .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
                if task.isEmpty {
                    Text("一句话交代，比如「看一下这个仓库的单元测试为什么失败，给出修复方案」。回车发送，Shift+回车换行")
                        .font(.system(size: FS.body)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).padding(.leading, 6).allowsHitTesting(false)
                }
            }
            Text("项目目录").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6))
            HStack(spacing: 6) {
                TextField("/Users/…/项目", text: $dir).textFieldStyle(.plain).font(.system(size: FS.body))
                    .padding(.horizontal, 8).padding(.vertical, 5).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
                pill("选择…") { pick() }
            }
            if !recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(recent.prefix(8), id: \.self) { p in
                            Button { dir = p } label: {
                                Text((p as NSString).lastPathComponent).font(.system(size: FS.small)).padding(.horizontal, 10).padding(.vertical, 3)
                                    .foregroundStyle(dir == p ? Color.black : Color(white: 0.8))
                                    .background(dir == p ? Color.white : Color(white: 0.17), in: Capsule())
                            }.buttonStyle(.plain).help(p)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button(action: submit) {
                    Text("开会话").font(.system(size: FS.button, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 5)
                        .foregroundStyle(.white).background(crewPurple.opacity(canSend ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).disabled(!canSend)
                Text(trust ? "工具调用自动批准（Kiro Crew 留审计），可在设置里关掉" : "工具调用要批准：遇到时这一轮会停下，提示你去 Kiro Crew 批准")
                    .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).fixedSize(horizontal: false, vertical: true)
            }
            if !msg.isEmpty { Text(msg).font(.system(size: FS.small)).foregroundStyle(crewRed) }
        }
        .padding(12).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 10))
    }

    var canSend: Bool { installed && !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !dir.trimmingCharacters(in: .whitespaces).isEmpty }

    func submit() {
        guard canSend else { return }
        let d = (dir.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        if let e = crew.start(task: task, cwd: d) { msg = e; return }
        msg = ""; task = ""; dir = d
    }

    func pick() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        if !dir.isEmpty { p.directoryURL = URL(fileURLWithPath: dir) }
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let u = p.url { dir = u.path }
    }
}

func crewPill(_ t: String, prominent: Bool = false, _ act: @escaping () -> Void) -> some View {
    Button(action: act) {
        Text(t).font(.system(size: FS.button)).padding(.horizontal, 11).padding(.vertical, 4)
            .foregroundStyle(prominent ? Color.white : Color(white: 0.85))
            .background(prominent ? crewPurple : Color(white: 0.2), in: Capsule())
    }.buttonStyle(.plain)
}
private func pill(_ t: String, _ act: @escaping () -> Void) -> some View { crewPill(t, act) }

/// 一个会话：要办的事、目录、状态、过程、每轮的回答；能接着说、在 Kiro Crew 打开
struct CrewRunCard: View {
    var run: CrewRun
    @ObservedObject var crew = CrewStore.shared
    @State private var text = ""
    @State private var composing = false
    @State private var expanded = false
    @State private var showOld = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                badge
                Text(run.task).font(.system(size: FS.body)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            Text(run.cwd + (run.trust ? " · 自动批准" : " · 要批准")).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.5)).lineLimit(1).truncationMode(.head)
            if run.turns.count > 1 {
                Button { showOld.toggle() } label: {
                    Text(showOld ? "收起前面几轮" : "前面还有 \(run.turns.count - 1) 轮").font(.system(size: FS.small)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1))
                }.buttonStyle(.plain)
                if showOld { ForEach(run.turns.dropLast()) { t in turnView(t, latest: false) } }
            }
            if let t = run.last { turnView(t, latest: true) }
            if composing && !run.running { composer }
            HStack(spacing: 8) {
                if !run.slot.isEmpty { crewPill("在 Kiro Crew 打开", prominent: run.last?.phase == "asked") { CrewCLI.open(run.slot) } }
                if run.running { crewPill("取消") { crew.cancel(run.id) } }
                else {
                    if !composing { crewPill("接着说") { composing = true } }
                    crewPill("从列表移除") { crew.remove(run.id) }
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder var badge: some View {
        switch run.last?.phase {
        case "running": Badge(text: "在跑", fg: crewBlue, bg: Color(red: 0.11, green: 0.17, blue: 0.29), fs: FS.small)
        case "done": Badge(text: "做完了", fg: crewGreen, bg: Color.green.opacity(0.15), fs: FS.small)
        case "asked": Badge(text: "要你处理", fg: crewOrange, bg: Color.orange.opacity(0.16), fs: FS.small)
        default: Badge(text: "没成功", fg: crewRed, bg: Color.red.opacity(0.15), fs: FS.small)
        }
    }

    @ViewBuilder func turnView(_ t: CrewTurn, latest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if latest && run.turns.count > 1 || !latest { Text("你说：" + t.sent).font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55)).lineLimit(2) }
            switch t.phase {
            case "running":
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(run.progress.isEmpty ? (run.slot.isEmpty ? "正在开会话…" : "Kiro Crew 在跑…") : run.progress)
                        .font(.system(size: FS.small)).foregroundStyle(Color(white: 0.6)).lineLimit(1)
                }
            case "asked":
                ForEach(t.asks, id: \.self) { a in Text(a).font(.system(size: FS.small)).foregroundStyle(crewOrange).lineLimit(3) }
                if !t.answer.isEmpty { answerText(t.answer, latest: latest) }
                Text("这一轮已停下：点「在 Kiro Crew 打开」，在那里批准或回答后让它接着做").font(.system(size: FS.small)).foregroundStyle(Color(white: 0.55))
            case "done":
                answerText(t.answer, latest: latest)
            default:
                Text(t.error).font(.system(size: FS.small)).foregroundStyle(crewRed).fixedSize(horizontal: false, vertical: true)
                if !t.answer.isEmpty { answerText(t.answer, latest: latest) }
            }
        }
    }

    @ViewBuilder func answerText(_ a: String, latest: Bool) -> some View {
        let long = a.count > 260 || a.split(separator: "\n").count > 6
        Text(asstMarkdown(a)).font(.system(size: FS.body)).foregroundStyle(Color(white: 0.88))
            .lineLimit(long && !(expanded && latest) ? 6 : nil).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 6))
        if long && latest {
            Button { expanded.toggle() } label: { Text(expanded ? "折叠" : "展开全部").font(.system(size: FS.small)).foregroundStyle(Color(red: 0.62, green: 0.54, blue: 1)) }.buttonStyle(.plain)
        }
    }

    var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                ReplyTextField(text: $text, dark: true, onSubmit: send, onAttach: { _ in })
                    .frame(height: 58).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 6))
                if text.isEmpty {
                    Text("接着这个会话说一句，回车发送").font(.system(size: FS.body)).foregroundStyle(Color(white: 0.45)).padding(.top, 6).padding(.leading, 6).allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                crewPill("发送", prominent: true) { send() }
                crewPill("收起") { composing = false }
            }
        }
    }

    func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        crew.reply(run.id, t); text = ""; composing = false
    }
}
