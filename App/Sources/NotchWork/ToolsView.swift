import AppKit
import SwiftUI

// MARK: - 设置页：默认 AI、外部工具（一键安装/更新）

/// 默认 AI：一键动作、生成动作、找可固化流程、每晚整合、主题卡片、云之家总结都用它
struct DefaultAISection: View {
    @ObservedObject var tools = ToolsStore.shared
    @State private var pick = AIPrefs.chosen?.rawValue ?? ""
    var body: some View {
        let _ = tools.tick
        let inst = AIRuntime.allCases.filter { $0.installed }
        let auto = inst.first { !HealthCache.unusable($0) } ?? inst.first
        Section("默认 AI（后台问答用哪个）") {
            Picker("用哪个", selection: $pick) {
                Text("自动：" + (auto.map { "本机第一个能用的（现在是 \($0.label)）" } ?? "本机还没有")).tag("")
                ForEach(AIRuntime.allCases) { rt in
                    if inst.contains(rt) || pick == rt.rawValue {
                        Text(rt.label + (!inst.contains(rt) ? "（没装）" : HealthCache.unusable(rt) ? "（已装，不可用）" : "")).tag(rt.rawValue)
                    }
                }
            }
            .onChange(of: pick) { _, v in AIPrefs.chosen = AIRuntime(rawValue: v); tools.tick += 1 }
            if inst.isEmpty {
                Text("本机一个 AI 命令行都没找到。下面「外部工具」里选一个一键安装，装好登录后就能用。")
                    .font(.caption).foregroundStyle(Pal.orange)
            } else if let c = AIRuntime(rawValue: pick), !c.installed {
                Text("选的 \(c.label) 没装，暂时用 \(auto?.label ?? "")。").font(.caption).foregroundStyle(Pal.orange)
            } else if let c = AIRuntime(rawValue: pick), let h = HealthCache.get(c), h.state == .unusable {
                Text("选的 \(c.label) 现在不可用：\(h.reason)").font(.caption).foregroundStyle(Pal.orange)
            } else {
                Text("一键动作、新建动作时判断怎么做、找可固化的流程、每晚整合、主题卡片、云之家总结都用它。「助手」页签在页签上单独选；回复 Kiro 对话固定用 Kiro。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// 外部工具：逐个列出，没装的一键安装，装了的可更新
struct ExternalToolsSection: View {
    @ObservedObject var store = ToolsStore.shared
    var body: some View {
        Section {
            if store.status.isEmpty && store.checking {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在检测本机装了哪些…").font(.caption).foregroundStyle(.secondary) }
            }
            if ToolFinder.find("npm") == nil {
                NodeHintRow()
            }
            ForEach(ExtTool.all) { t in ToolRow(tool: t) }
        } header: {
            HStack {
                Text("外部工具（命令行）")
                Spacer()
                if store.checking && !store.status.isEmpty { ProgressView().controlSize(.mini) }
                Button("重新检测") { store.check(refreshShell: true) }.buttonStyle(.link).font(.caption).disabled(store.checking)
            }
        } footer: {
            Text("npm 包按本机 npm 自己的设置装（下载源、全局目录都不改），已经装过的照原来的位置更新；官方脚本装在各家默认位置。多数工具装好后要先在终端登录一次。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { if store.status.isEmpty { store.check() } }
    }
}

struct NodeHintRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("本机没找到 Node.js（npm），用 npm 装的工具要先装它。").foregroundStyle(Pal.orange)
            HStack(spacing: 8) {
                if ToolFinder.find("brew") != nil { CopyCommand(text: "brew install node") }
                Link("到 nodejs.org 下载", destination: URL(string: "https://nodejs.org")!).font(.caption)
            }
        }
    }
}

/// 一行可复制的命令
struct CopyCommand: View {
    var text: String
    @State private var copied = false
    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(2)
                .padding(.horizontal, 6).padding(.vertical, 3).background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            Button(copied ? "已复制" : "复制") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            }.font(.caption)
        }
    }
}

struct ToolRow: View {
    var tool: ExtTool
    @ObservedObject var store = ToolsStore.shared
    @State private var tryMsg = ""
    @State private var trying = false

    var body: some View {
        let st = store.status[tool.id]
        let job = store.jobs[tool.id]
        let _ = store.tick
        let health = tool.runtime.flatMap { HealthCache.get($0) }
        let unusable = st?.installed == true && health?.state == .unusable
        let checkingHealth = tool.runtime.map { store.healthChecking.contains($0) } ?? false
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(tool.name)
                        Text(tool.cli).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        if let rt = tool.runtime { Text(rt.acpArgs != nil ? "问答 · 助手" : "问答").font(.caption2).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Color.gray.opacity(0.12), in: Capsule()) }
                    }
                    Text(tool.what).font(.caption).foregroundStyle(.secondary)
                    if let st, st.installed {
                        Text((st.version.map { "版本 \($0) · " } ?? "") + (st.path ?? "")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                        if !st.note.isEmpty { Text(st.note).font(.caption).foregroundStyle(Pal.orange) }
                        if unusable, let h = health {
                            Text("不可用：" + h.reason).font(.caption).foregroundStyle(Pal.orange).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        if checkingHealth { Text("正在检测能不能用…").font(.caption).foregroundStyle(.secondary) }
                    }
                    if !tryMsg.isEmpty { Text(tryMsg).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                }
                Spacer()
                if st == nil {
                    EmptyView()
                } else if st!.installed && unusable {
                    Badge(text: "已装，不可用", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                    if let rt = tool.runtime {
                        Button("重新检测") { store.checkHealth(force: true, only: [rt]) }.disabled(checkingHealth)
                    }
                } else if st!.installed {
                    Badge(text: "已装", fg: Pal.green, bg: Pal.green.opacity(0.12))
                } else {
                    Badge(text: "没装", fg: Pal.orange, bg: Pal.orange.opacity(0.12))
                }
                buttons(st, job)
            }
            if let job { JobView(tool: tool, job: job) }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    func buttons(_ st: ToolStatus?, _ job: InstallJob?) -> some View {
        let running = job?.phase == .running
        if let rt = tool.runtime, st?.installed == true {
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
        if case .app(let u) = tool.how {
            if st?.installed != true { Link("去官网下载", destination: URL(string: u)!) }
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
    var tool: ExtTool
    var job: InstallJob
    @ObservedObject var store = ToolsStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                switch job.phase {
                case .running:
                    ProgressView().controlSize(.small)
                    Text(job.update ? "正在更新…" : "正在安装…").font(.caption)
                case .ok:
                    Text(job.update ? "更新好了" : "装好了").font(.caption).foregroundStyle(Pal.green)
                    if let v = store.status[tool.id]?.version { Text("版本 \(v)").font(.caption).foregroundStyle(.secondary) }
                    if let rt = tool.runtime, !job.update { Text("第一次用先在终端运行 \(rt.loginHint) 登录").font(.caption).foregroundStyle(.secondary) }
                    else if tool.id == "yzj-cli", !job.update { Text("第一次用先在终端运行 yzj-cli auth login 登录").font(.caption).foregroundStyle(.secondary) }
                case .failed:
                    Text(job.update ? "没更新成" : "没装成").font(.caption).foregroundStyle(.red)
                }
                Spacer()
                if job.phase != .running { Button("收起") { store.dismiss(tool.id) }.buttonStyle(.link).font(.caption) }
            }
            if !job.command.isEmpty && job.phase == .running {
                Text("$ " + job.command).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !job.output.isEmpty {
                ScrollViewReader { p in
                    ScrollView {
                        Text(job.output).font(.system(.caption2, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled).id("out")
                    }
                    .frame(height: 96)
                    .padding(6).background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .onChange(of: job.output.count) { _, _ in p.scrollTo("out", anchor: .bottom) }
                }
            }
            if job.phase == .failed {
                if let e = job.error { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                HStack(spacing: 8) {
                    Text("手动安装：").font(.caption).foregroundStyle(.secondary)
                    CopyCommand(text: tool.manualCommand)
                    Link("官网说明", destination: URL(string: tool.site)!).font(.caption)
                }
            }
        }
        .padding(8).background(Color.gray.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}
