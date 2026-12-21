import AppKit
import SwiftUI

/// The two jobs share one local-time deadline. The digest already applies conversation
/// changes before memory merges, and keeps their undo history in the same record.
@MainActor
final class DailyTasks: ObservableObject {
    static let shared = DailyTasks(file: URL(fileURLWithPath: Paths.home).appendingPathComponent("daily-tasks.json"))
    struct Plan: Codable {
        var minute = 23 * 60
        var lastSlot: String?
        var codeSlot: String?
        var lastResult = ""
    }
    @Published private(set) var plan: Plan
    @Published private(set) var phase = ""
    @Published private(set) var next: Date?
    @Published private(set) var saveError = ""
    private let file: URL
    private var timer: Timer?
    private var started = false
    var running: Bool { !phase.isEmpty }
    var timeLabel: String { String(format: "%02d:%02d", plan.minute / 60, plan.minute % 60) }

    init(file: URL) {
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Plan.self, from: data),
           (0..<1440).contains(saved.minute) { plan = saved }
        else { plan = Plan() }
    }

    private func save() {
        do {
            try JSONEncoder().encode(plan).write(to: file, options: .atomic)
            saveError = ""
        } catch { saveError = "定时设置未保存，请检查数据目录权限" }
    }

    func schedule(at now: Date) -> (slot: String, next: Date) {
        let cal = Calendar.autoupdatingCurrent
        let clock = DateComponents(hour: plan.minute / 60, minute: plan.minute % 60, second: 0)
        let upcoming = cal.nextDate(after: now, matching: clock, matchingPolicy: .nextTime,
                                    repeatedTimePolicy: .first) ?? now.addingTimeInterval(86400)
        let previous = cal.date(byAdding: .day, value: -1, to: upcoming) ?? now
        return (dayFmt.string(from: previous), upcoming)
    }

    func setTime(_ minute: Int, now: Date = Date()) {
        guard !running, minute != plan.minute, (0..<1440).contains(minute) else { return }
        plan.minute = minute
        // A deliberate edit starts at the next occurrence, never a retroactive run.
        plan.lastSlot = schedule(at: now).slot
        plan.codeSlot = nil
        save()
        arm(now)
    }

    func start() {
        guard !started else { return }
        started = true
        let digest = DigestEngine.shared
        digest.prepareDaily()
        if plan.lastSlot == nil {
            plan.lastSlot = digest.state.lastSlot ?? schedule(at: Date()).slot
            save()
        }
        for (center, event) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
                                (NotificationCenter.default, NSNotification.Name.NSSystemClockDidChange),
                                (NotificationCenter.default, NSNotification.Name.NSSystemTimeZoneDidChange)] {
            center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.check() }
            }
        }
        check()
    }

    private func arm(_ now: Date) {
        timer?.invalidate()
        let due = schedule(at: now).next
        next = due
        guard started else { return }
        let t = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func check() {
        let now = Date()
        arm(now)
        guard !running, schedule(at: now).slot > (plan.lastSlot ?? "") else { return }
        Task { await runAll(manual: false) }
    }

    func runAll(manual: Bool) async {
        await execute(manual: manual, now: Date(), code: {
            if DigestEngine.shared.running {
                phase = "等待手动小结完成"
                while DigestEngine.shared.running { try? await Task.sleep(nanoseconds: 250_000_000) }
                phase = "正在整理代码日报"
            }
            let reports = CodeReports.shared
            if reports.running {
                while reports.running { try? await Task.sleep(nanoseconds: 250_000_000) }
            } else { await reports.refresh() }
            if !reports.error.isEmpty { return "代码日报失败 · " + reports.error }
            return reports.latest?.warnings.isEmpty == true ? "代码日报完成" : "代码日报部分未覆盖"
        }, digest: {
            let engine = DigestEngine.shared
            let due = engine.memDue(Date())
            switch await engine.run(manual: manual) {
            case .failed(let message): return "小结失败 · " + message
            case .skipped: return "小结无变化"
            case .done: return due ? "小结完成，已检查记忆" : "小结完成"
            }
        })
    }

    func execute(manual: Bool, now: Date, code: () async -> String, digest: () async -> String) async {
        let slot = schedule(at: now).slot
        guard !running, manual || slot > (plan.lastSlot ?? "") else { return }
        phase = "正在整理代码日报"
        if manual || plan.codeSlot != slot {
            plan.lastResult = await code()
            if !manual { plan.codeSlot = slot; save() }
        }
        phase = "正在整理事项和到期记忆"
        let result = await digest()
        plan.lastResult = clockFmt.string(from: now) + " · " + plan.lastResult + " · " + result
        if !manual { plan.lastSlot = slot; plan.codeSlot = nil }
        save()
        phase = ""
        if started { check() }
    }
}

struct DailyTaskSettings: View {
    @ObservedObject private var tasks = DailyTasks.shared
    @ObservedObject private var digest = DigestEngine.shared
    @ObservedObject private var reports = CodeReports.shared

    private var time: Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: tasks.plan.minute / 60, minute: tasks.plan.minute % 60,
                                  second: 0, of: Date()) ?? Date()
        }, set: { date in
            let cal = Calendar.current
            tasks.setTime(cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date))
        })
    }

    var body: some View {
        HStack {
            DatePicker("每天开始时间", selection: time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.field).fixedSize().disabled(tasks.running)
            Spacer()
            if let next = tasks.next {
                Text("下次 " + clockFmt.string(from: next)).font(UI.meta).foregroundStyle(.secondary)
            }
            Button("立即按顺序执行") { Task { await tasks.runAll(manual: true) } }
                .disabled(tasks.running || reports.running || digest.running)
        }
        VStack(alignment: .leading, spacing: UI.row) {
            Label("代码日报 · 按功能点汇总开发进展", systemImage: "1.circle")
            Label("事项小结 · 合并同一需求的对话，无变化时跳过", systemImage: "2.circle")
            Label("记忆整合 · 满 7 天随小结处理" + (digest.memNext.map { "，下次约 " + dayFmt.string(from: $0) } ?? ""),
                  systemImage: "3.circle")
            Text("修改后从下一个设定时间开始。休眠或退出期间错过的任务，会在唤醒或启动后补跑一轮。")
                .font(UI.caption).foregroundStyle(.secondary)
            if tasks.running {
                HStack { ProgressView().controlSize(.small); Text(tasks.phase) }
            } else if !tasks.plan.lastResult.isEmpty {
                Text(tasks.plan.lastResult).font(UI.meta).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !tasks.saveError.isEmpty { Text(tasks.saveError).foregroundStyle(.orange) }
        }
        HStack {
            Text(digest.note.isEmpty ? "还没有事项小结" : digest.note).font(UI.meta).foregroundStyle(.secondary)
            Spacer()
            Button("只整理事项和到期记忆") { Task { await digest.run(manual: true) } }
                .disabled(tasks.running || digest.running || reports.running)
        }
    }
}
