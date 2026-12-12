import AppKit
import SwiftUI

/// 调试用：NOTCH_SNAP=输出目录 时不弹任何窗口给人看，在屏幕外渲染备忘界面，
/// 并走一遍「新建、打字自动记下、插图、关闭、空白新建、重开、删图」的流程，结果打印到标准输出。
/// 配合 NOTCH_HOME 用测试数据目录（目录里要有 pics/红.png、蓝.png）。
@MainActor
enum NoteSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        let store = Store.shared
        let pics = (dir as NSString).appendingPathComponent("pics")
        func png(_ n: String) -> URL { URL(fileURLWithPath: (pics as NSString).appendingPathComponent(n)) }
        func log(_ s: String) { print("[snap] " + s); fflush(stdout) }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        let model = NotchModel()

        func shot(_ win: NSWindow, _ name: String) {
            guard let host = win.contentView else { return }
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            }
        }
        func offscreen<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, dark: Bool = true) -> NSWindow {
            let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: w, height: h), styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.contentView = NSHostingView(rootView: v.frame(width: w, height: h)
                .background(dark ? Color(red: 0.07, green: 0.06, blue: 0.10) : Color.white))
            win.alphaValue = 0
            win.orderFront(nil)
            win.contentView?.layoutSubtreeIfNeeded()
            return win
        }
        /// 打开详情弹窗，等它排好版后把编辑框交给 step
        func openDetail(_ id: String, _ step: @escaping (NSWindow, RichEditorController) -> Void) {
            var ctl: RichEditorController?
            let win = offscreen(NoteDetail(id: id, model: model, store: store) { c, _ in ctl = c }, 520, 620)
            after(0.5) { if let c = ctl { step(win, c) } else { log("没拿到编辑框"); done() } }
        }
        func closeWin(_ win: NSWindow) { win.contentView = nil; win.orderOut(nil) }
        func imgExists(_ n: String) -> Bool { FileManager.default.fileExists(atPath: NoteImages.path(n)) }

        let before = store.notes.count
        // 1. 新建：打字，停顿后列表里自动出现
        openDetail(NoteDetail.newID) { w1, c in
            guard let tv = c.tv else { done(); return }
            w1.makeFirstResponder(tv)
            tv.insertText("新备忘第一行，", replacementRange: tv.selectedRange())
            log("刚打字，还没到 0.5 秒：条数 \(store.notes.count)（应为 \(before)）")
            after(1.0) {
                log("停顿后：条数 \(store.notes.count)（应为 \(before + 1)），内容：\(store.notes.first?.text ?? "")")
                // 2. 继续：插图、再打字
                c.insert(urls: [png("红.png")])
                tv.insertText("图后面的字", replacementRange: tv.selectedRange())
                after(1.2) {
                    let n = store.notes.first!
                    log("插图后自动保存的 Markdown：\(n.text.replacingOccurrences(of: "\n", with: "⏎"))，图片 \(n.images ?? [])")
                    shot(w1, "1-新建弹窗（已自动保存）.png")
                    // 3. 关闭
                    closeWin(w1)
                    after(0.6) {
                        let n2 = store.notes.first!
                        log("关闭后条数 \(store.notes.count)，图片文件还在：\((n2.images ?? []).allSatisfy(imgExists))")
                        // 4. 空白新建：不留
                        openDetail(NoteDetail.newID) { w2, _ in
                            closeWin(w2)
                            after(0.6) {
                                log("空白新建后关闭：条数 \(store.notes.count)（应仍为 \(before + 1)）")
                                // 5. 重开已有备忘，内容还在；删图
                                openDetail(n2.id) { w3, c3 in
                                    guard let tv3 = c3.tv, let s = tv3.textStorage else { done(); return }
                                    shot(w3, "2-重开已有备忘.png")
                                    let hasImg = s.string.contains("\u{FFFC}")
                                    log("重开后编辑框里有图：\(hasImg)，文字：\(s.string.replacingOccurrences(of: "\u{FFFC}", with: "【图】"))")
                                    let oldImgs = n2.images ?? []
                                    let str = s.string as NSString
                                    for i in 0..<str.length where str.character(at: i) == 0xFFFC { s.deleteCharacters(in: NSRange(location: i, length: 1)); break }
                                    tv3.didChangeText()
                                    after(1.2) {
                                        let n3 = store.notes.first(where: { $0.id == n2.id })!
                                        log("删图后自动保存：\(n3.text.replacingOccurrences(of: "\n", with: "⏎"))，图片 \(n3.images ?? [])；关闭前文件还在：\(oldImgs.allSatisfy(imgExists))")
                                        closeWin(w3)
                                        after(0.8) {
                                            log("关闭后被删的图片文件已清理：\(oldImgs.allSatisfy { !imgExists($0) })")
                                            // 6. 列表摘要、客户端卡片
                                            let lw = offscreen(NoteList(model: model, store: store).padding(16).foregroundStyle(.white), 420, 240)
                                            let cw = offscreen(ClientNoteCard(noteID: "legacy000001", store: store).padding(16), 620, 320, dark: false)
                                            after(1.0) { shot(lw, "3-列表摘要.png"); shot(cw, "4-客户端卡片（旧备忘）.png"); log("完成"); done() }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 调试用：NOTCH_QUICK_SNAP=输出目录（同时设 NOTCH_HOME=临时目录，目录里要有 pics/红.png）。
/// 在屏幕外渲染整个弹窗的备忘页签，走一遍顶上直接输入框：自动拿光标、打字停 1 秒自动保存、粘图、⌘↩ 开始新的一条、
/// 空内容不留、关弹窗时存好、切走页签时存好、长内容到上限后不再长高。结果打印到标准输出。
@MainActor
enum QuickNoteSnap {
    static func run(_ dir: String, done: @escaping () -> Void) {
        let store = Store.shared
        let red = URL(fileURLWithPath: ((dir as NSString).appendingPathComponent("pics") as NSString).appendingPathComponent("红.png"))
        func log(_ s: String) { print("[quick] " + s); fflush(stdout) }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        var ctl: RichEditorController?
        QuickNoteBox.probe = { ctl = $0 }
        let model = NotchModel()
        model.tab = 1
        model.panelOpen = true
        let win = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 690, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = NSHostingView(rootView: NotchExpanded(model: model, store: store).frame(width: 690, height: 720)
            .background(Color(red: 0.07, green: 0.06, blue: 0.10)).environment(\.colorScheme, .dark))
        win.alphaValue = 0
        win.orderFront(nil)
        func shot(_ name: String) {
            guard let host = win.contentView else { return }
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(name)))
            }
        }
        func type(_ s: String) { if let tv = ctl?.tv { tv.insertText(s, replacementRange: tv.selectedRange()) } }
        func flat(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\n", with: "⏎") }
        let before = store.notes.count
        after(0.6) {
            guard let c = ctl, let tv = c.tv else { log("没拿到输入框"); done(); return }
            log("切到备忘页签后输入框有光标：\(win.firstResponder === tv)")
            shot("1-备忘页签-空输入框.png")
            type("顶上直接输入的第一条，")
            after(0.6) {
                log("打字 0.6 秒时：条数 \(store.notes.count)（应为 \(before)）")
                after(0.8) {
                    let id1 = store.notes.first?.id
                    log("停手 1 秒后：条数 \(store.notes.count)（应为 \(before + 1)），内容：\(flat(store.notes.first?.text))")
                    c.insert(urls: [red])
                    type("图后面的字")
                    after(1.5) {
                        let n = store.notes.first
                        log("粘图后自动保存：同一条 \(n?.id == id1)，Markdown：\(flat(n?.text))，图片 \(n?.images ?? [])")
                        shot("2-输入框里图文穿插.png")
                        c.onSubmit()   // ⌘↩
                        after(0.8) {
                            guard let c2 = ctl, c2 !== c else { log("⌘↩ 后没换新输入框"); done(); return }
                            log("⌘↩ 后：输入框已清空 \(c2.isBlank)，有光标 \(win.firstResponder === c2.tv)，列表最上面是刚才那条 \(store.notes.first?.id == id1)，条数 \(store.notes.count)")
                            shot("3-新的一条后列表最上面.png")
                            c2.onSubmit()
                            after(0.6) {
                                log("空内容按 ⌘↩：条数 \(store.notes.count)（应仍为 \(before + 1)）")
                                type("关弹窗前没停手的一句")
                                model.panelOpen = false
                                after(0.8) {
                                    log("关弹窗后：条数 \(store.notes.count)（应为 \(before + 2)），最上面：\(flat(store.notes.first?.text))，输入框已清空 \((ctl?.isBlank) ?? false)")
                                    model.panelOpen = true
                                    after(0.4) {
                                        type("切走页签前的一句")
                                        model.tab = 0
                                        after(0.8) {
                                            log("切走页签后：条数 \(store.notes.count)（应为 \(before + 3)），最上面：\(flat(store.notes.first?.text))")
                                            model.tab = 1
                                            after(0.5) {
                                                log("切回备忘页签：输入框空 \((ctl?.isBlank) ?? false)，有光标 \(win.firstResponder === ctl?.tv)")
                                                type((1...30).map { "第 \($0) 行" }.joined(separator: "\n"))
                                                after(0.5) {
                                                    if let sv = ctl?.tv?.enclosingScrollView { log("长内容：内容高 \(Int(ctl!.height))，框高 \(Int(sv.frame.height))（上限 220）") }
                                                    shot("4-长内容到上限后内部滚动.png")
                                                    after(1.3) { log("完成，共 \(store.notes.count) 条"); NewlineSnap.run(dir, win: win, model: model, ctl: { ctl }, done: done) }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// 换行用例：在顶上输入框里用回车写多行（单个换行、连续空行、图片前后换行），保存后读回，在弹窗里打开，逐项比对
@MainActor
enum NewlineSnap {
    static func run(_ dir: String, win: NSWindow, model: NotchModel, ctl: @escaping () -> RichEditorController?, done: @escaping () -> Void) {
        let store = Store.shared
        let red = URL(fileURLWithPath: ((dir as NSString).appendingPathComponent("pics") as NSString).appendingPathComponent("红.png"))
        func log(_ s: String) { print("[newline] " + s); fflush(stdout) }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func show(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\u{FFFC}", with: "【图】") }
        guard let c0 = ctl() else { log("没拿到输入框"); done(); return }
        c0.onSubmit()   // 先把上一段长内容收下，换一个空框
        after(0.6) {
            guard let c = ctl(), let tv = c.tv else { log("没拿到新输入框"); done(); return }
            win.makeFirstResponder(tv)
            func typeLine(_ s: String) { tv.insertText(s, replacementRange: tv.selectedRange()) }
            func enter() { tv.insertNewline(nil) }   // 真实按回车走的就是这一步
            typeLine("第一行"); enter(); typeLine("第二行"); enter(); enter(); enter(); typeLine("隔两个空行"); enter()
            c.insert(urls: [red]); enter(); typeLine("图后一行"); enter(); enter(); typeLine("末行")
            let typed = tv.textStorage?.string ?? ""
            log("输入框里：\(show(typed))")
            after(1.6) {
                let n = store.notes.first!
                log("存下的 Markdown：\(show(n.text))")
                // 从磁盘读回
                let disk = (try? JSONDecoder().decode(DataFile.self, from: Data(contentsOf: URL(fileURLWithPath: Paths.data))))?.notes?.first { $0.id == n.id }?.text ?? ""
                log("磁盘读回与内存一致：\(disk == n.text)")
                log("摘要：\(show(NoteMD.summary(n.text)))")
                c.onSubmit()
                after(0.6) {
                    var dctl: RichEditorController?
                    let w2 = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 520, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
                    w2.contentView = NSHostingView(rootView: NoteDetail(id: n.id, model: model, store: store) { c, _ in dctl = c }.frame(width: 520, height: 620))
                    w2.alphaValue = 0; w2.orderFront(nil)
                    after(0.6) {
                        let got = dctl?.tv?.textStorage?.string ?? ""
                        log("弹窗里：\(show(got))")
                        log("弹窗里和输入时一样：\(got == typed)")
                        // 弹窗里不改直接关，再打开一次，确认没被改坏
                        w2.contentView = nil; w2.orderOut(nil)
                        after(0.6) {
                            let n2 = store.notes.first { $0.id == n.id }!
                            log("弹窗关闭后 Markdown 不变：\(n2.text == n.text)")
                            detailCase(n2.images ?? [])
                        }
                    }
                }
            }
        }
        /// 已有弹窗编辑：在弹窗里写多行纯文字，关掉再打开，逐项比对；再看一条旧格式备忘打开、关闭后有没有被改坏
        func detailCase(_ imgs: [String]) {
            var dctl: RichEditorController?
            let w = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 520, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: NoteDetail(id: NoteDetail.newID, model: model, store: store) { c, _ in dctl = c }.frame(width: 520, height: 620))
            w.alphaValue = 0; w.orderFront(nil)
            after(0.6) {
                guard let tv = dctl?.tv else { log("没拿到弹窗编辑框"); done(); return }
                w.makeFirstResponder(tv)
                for (i, l) in ["甲", "乙", "", "", "丙"].enumerated() { if i > 0 { tv.insertNewline(nil) }; tv.insertText(l, replacementRange: tv.selectedRange()) }
                let typed = tv.textStorage?.string ?? ""
                w.contentView = nil; w.orderOut(nil)
                after(0.8) {
                    let n = store.notes.first!
                    log("弹窗新建多行存下：\(show(n.text))")
                    var c2: RichEditorController?
                    let w2 = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 520, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
                    w2.contentView = NSHostingView(rootView: NoteDetail(id: n.id, model: model, store: store) { c, _ in c2 = c }.frame(width: 520, height: 620))
                    w2.alphaValue = 0; w2.orderFront(nil)
                    after(0.6) {
                        log("弹窗重开和输入时一样：\((c2?.tv?.textStorage?.string ?? "") == typed)")
                        w2.contentView = nil; w2.orderOut(nil)
                        // 旧格式（修之前存的）：图片前后的换行是「没有才补」的
                        let im = imgs.first ?? "x.png"
                        let old = "对方是否看见\n![](\(im))\n\n\ndasd\n![](\(im))"
                        let oid = "oldfmt000001"
                        store.mutate { d in d.notes?.insert(Note(id: oid, text: old, createdAt: nowString(), images: [im]), at: 0) }
                        var c3: RichEditorController?
                        let w3 = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 520, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
                        w3.contentView = NSHostingView(rootView: NoteDetail(id: oid, model: model, store: store) { c, _ in c3 = c }.frame(width: 520, height: 620))
                        w3.alphaValue = 0; w3.orderFront(nil)
                        after(0.6) {
                            let shown1 = c3?.tv?.textStorage?.string ?? ""
                            log("旧备忘打开显示：\(show(shown1))")
                            w3.contentView = nil; w3.orderOut(nil)
                            after(0.8) {
                                let t = store.notes.first { $0.id == oid }?.text ?? ""
                                log("旧备忘不改直接关闭后：\(show(t))；图片还在 \(store.notes.first { $0.id == oid }?.images ?? [])")
                                var c4: RichEditorController?
                                let w4 = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 520, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
                                w4.contentView = NSHostingView(rootView: NoteDetail(id: oid, model: model, store: store) { c, _ in c4 = c }.frame(width: 520, height: 620))
                                w4.alphaValue = 0; w4.orderFront(nil)
                                after(0.6) {
                                    log("旧备忘再打开显示不变：\((c4?.tv?.textStorage?.string ?? "") == shown1)")
                                    w4.contentView = nil; w4.orderOut(nil)
                                    after(0.5) { log("完成"); done() }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
