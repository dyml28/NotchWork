import AppKit
import SwiftUI

/// 调试用：NOTCH_ACTEDIT_SNAP=输出目录（同时设 NOTCH_HOME=临时目录，不碰真实数据）。
/// 无界面走一遍「手动新建 → 参数自动列出 → 编辑 → 执行（只读）→ 删除」，并在屏幕外渲染表单。
@MainActor
enum ActionEditSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = ActionStore.shared
        store.quiet = true
        Task { @MainActor in await go(dir, store); print("[acteditsnap] done"); done() }
    }

    static func go(_ dir: String, _ store: ActionStore) async {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        print("[acteditsnap] 动作目录：\(store.dir)，已有 \(store.cards.count) 个")
        // 1) 新建
        var d = ActionDraft()
        d.name = "数文件"; d.icon = "📂"
        d.text = "请数一下目录 {{folder}} 里有多少个文件，只回答一个数字和一句话。{{note}}"
        d.syncParams()
        print("[acteditsnap] 提示词里列出参数：\(d.params.map { $0.key })")
        d.params[0].label = "要数的目录"; d.params[0].kind = "folder"
        d.params[1].label = "备注（可空）"; d.params[1].kind = "multi"
        d.cwd = "{{folder}}"
        print("[acteditsnap] 只读提示词，自动勾上写？\(d.autoWrites())")
        var w = ActionDraft(); w.text = "把改动提交并推送到远端"
        print("[acteditsnap] 含「推送」的提示词自动勾上：\(w.autoWrites())，命中 \(w.writeHits)；手动取消后不再自动：", terminator: "")
        w.writes = false; w.writesTouched = true; print(!w.autoWrites())
        var bad = ActionDraft(); bad.name = "x"
        print("[acteditsnap] 缺提示词的提示：\(bad.problem ?? "无")")
        let c = store.create(d)
        print("[acteditsnap] 新建：id=\(c.id) source=\(c.source) 工具=\(c.tools) writes=\(c.writes) 参数=\(c.params.map { "\($0.key):\($0.kind)/multi=\($0.multi.map(String.init) ?? "nil")" })")
        let file = (store.dir as NSString).appendingPathComponent(c.id + ".json")
        print("[acteditsnap] 卡文件存在：\(fm.fileExists(atPath: file))；store 里卡数 \(store.cards.count)")
        // 渲染：新建表单、编辑表单、动作页
        let m0 = NotchModel(); m0.tab = 4; m0.detail = "actnew"
        await ActionSnap.shot(m0, 640, 860, "edit-new.png", dir)
        let m1 = NotchModel(); m1.tab = 4; m1.detail = "actedit:" + c.id
        await ActionSnap.shot(m1, 640, 860, "edit-existing.png", dir)
        let m2 = NotchModel(); m2.tab = 4
        await ActionSnap.shot(m2, 560, 520, "edit-tab.png", dir)
        // 2) 编辑：改名、加选项参数；提示词改后参数跟着变
        var e = ActionDraft(store.cards.first { $0.id == c.id }!)
        e.name = "数文件（改）"
        e.text = "请数一下目录 {{folder}} 里最近 {{days}} 天改过的文件有多少个，只回答一个数字。"
        e.syncParams()
        print("[acteditsnap] 改提示词后参数：\(e.params.map { $0.key })（folder 的设置保留：\(e.params.first { $0.key == "folder" }?.kind ?? "?")）")
        if let i = e.params.firstIndex(where: { $0.key == "days" }) { e.params[i].kind = "choice"; e.params[i].options = "1, 3, 7"; e.params[i].defaultValue = "3"; e.params[i].label = "最近几天" }
        store.update(e)
        let c2 = store.cards.first { $0.id == c.id }!
        print("[acteditsnap] 编辑后：id 不变=\(c2.id == c.id)，名称=\(c2.name)，days=\(c2.params.first { $0.key == "days" }.map { "\($0.kind) \($0.options ?? []) 默认\($0.defaultValue ?? "")" } ?? "无")，来源仍是 \(c2.source)，创建时间保留=\(c2.createdAt == c.createdAt)")
        // 3) 执行（只读，走 kiro 真跑一次）
        let folder = (dir as NSString).appendingPathComponent("count-me")
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        for n in ["a.txt", "b.txt", "c.txt"] { fm.createFile(atPath: (folder as NSString).appendingPathComponent(n), contents: Data()) }
        let rid = store.run(c2, values: ["folder": folder, "days": "3"])
        let r = await ActionSnap.waitRun(store, rid, max: 240)
        print("[acteditsnap] 执行：\(r?.status ?? "?")，摘要：\(r?.summary.prefix(80) ?? "")，目录=\(r?.cwd ?? "")")
        print("[acteditsnap] 参数记忆：folder 记下 \(store.ranked(c2, "folder").map { $0.value.suffix(8) })")
        // 4) 删除
        print("[acteditsnap] 删除前：卡 \(store.cards.count) 张，这个动作的执行记录 \(store.runs.filter { $0.cardId == c.id }.count) 条")
        let err = store.deleteCard(c2)
        print("[acteditsnap] 删除：错误=\(err ?? "无")，卡文件还在=\(fm.fileExists(atPath: file))，store 卡数 \(store.cards.count)，历史里这个动作剩 \(store.runs.filter { $0.cardId == c.id }.count) 条")
        let del = (store.stateDir as NSString).appendingPathComponent("deleted")
        print("[acteditsnap] deleted/ 里：\((try? fm.contentsOfDirectory(atPath: del)) ?? [])")
        let m3 = NotchModel(); m3.tab = 4
        await ActionSnap.shot(m3, 560, 420, "edit-after-delete.png", dir)
        // 删除确认页
        var keep = ActionDraft(); keep.name = "留着"; keep.text = "读一下 {{x}}"; keep.syncParams()
        let k = store.create(keep)
        let m4 = NotchModel(); m4.tab = 4; m4.detail = "actedit:" + k.id
        await ActionSnap.shot(m4, 640, 700, "edit-simple.png", dir)
        _ = store.deleteCard(k)
        print("[acteditsnap] 收尾后卡数 \(store.cards.count)（临时目录里，随目录一起清掉）")
    }
}
