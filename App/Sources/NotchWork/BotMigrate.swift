import Foundation

// MARK: - 旧格式 bot 说明迁移成「名字 + 负责的事项 + 能力」
// 以前每个 bot 文件下面是一大段「完整说明」（命令用法、数据怎么组织、常见请求怎么办、怎么叫别的 bot）。
// 现在命令用法搬进了能力说明（assistant/caps/），怎么叫别的 bot 由桌宠统一给，bot 文件只剩文件头。
// 迁移：按「## 」分段，和桌宠自带过的段落（BotLegacy）或现在能力说明里的段落一样的去掉；
// 开头重复的「# 名字」「> 职责」去掉；剩下的（主人自己写的、改过的）接在负责的事项后面，内容不丢。
// 迁完存成新格式（format: 2，负责的事项多行放在文件头下面）；已经是新格式的不再动，所以迁几次都一样。
// 自定义 bot 和 overrides/ 里改过的内置 bot 都迁；迁完和内置那份一样的覆盖文件删掉。

enum BotMigrate {
    /// 拆出文件头（--- 之间）和正文
    static func splitFront(_ t: String) -> (front: [String], body: String) {
        let l = t.components(separatedBy: "\n")
        if l.first?.trimmingCharacters(in: .whitespaces) == "---",
           let e = l.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            return (Array(l[1..<e]), l[(e + 1)...].joined(separator: "\n"))
        }
        return ([], t)
    }

    /// 开头（第一个「## 」之前）和各段（每段带自己的「## 」标题行）
    static func sections(_ body: String) -> (pre: [String], secs: [String]) {
        var pre: [String] = [], secs: [[String]] = []
        for l in body.components(separatedBy: "\n") {
            if l.hasPrefix("## ") { secs.append([l]) }
            else if secs.isEmpty { pre.append(l) }
            else { secs[secs.count - 1].append(l) }
        }
        return (pre, secs.map { $0.joined(separator: "\n") })
    }

    /// 比较用：「小助手」算「bot」，空白不计
    static func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "小助手", with: "bot")
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 正文里命令用法以外的内容（补充）；没有就是空
    static func extra(_ body: String, known: Set<String>? = nil) -> String {
        let k = known ?? BotLegacy.sections.union(AssistCaps.allSections())
        let (pre, secs) = sections(body)
        // 开头：去掉标题行「# 名字」和「> 职责」
        let p = pre.filter { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            return !(t.hasPrefix("# ") || t.hasPrefix(">"))
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = secs.filter { !k.contains(norm($0)) && !BotLegacy.retired(norm($0)) }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return ([p] + kept).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 一个文件迁成新格式后的全文；已经是新格式就原样返回
    static func migrated(key: String, text: String, known: Set<String>) -> String {
        if splitFront(text).front.contains(where: { $0.replacingOccurrences(of: " ", with: "") == "format:2" }) { return text }
        return BotDoc.from(key: key, text: text).text
    }

    /// 其它 bot 正在用的名字（换回内置名字前看一眼，免得重名）
    private static func names(except: String) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: AssistFiles.helpers)) ?? []).filter { $0.hasSuffix(".md") && $0 != except + ".md" && $0 != BotAdmin.coordinatorKey + ".md" }
            .compactMap { f in (try? String(contentsOfFile: (AssistFiles.helpers as NSString).appendingPathComponent(f), encoding: .utf8)).map { BotDoc.from(key: String(f.dropLast(3)), text: $0).name } })
    }

    private static var done = false
    /// 这次运行第一次读名单时迁一次
    static func once() { if !done { done = true; run() } }

    /// 迁移说明文件夹里的所有 bot（自定义的、内置的、覆盖文件），返回改了几个
    @discardableResult
    static func run() -> Int {
        let fm = FileManager.default
        let known = BotLegacy.sections.union(AssistCaps.allSections())
        var n = 0
        for dir in [AssistFiles.helpers, BotAdmin.overrides] {
            let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            for f in files where f.hasSuffix(".md") && !f.hasPrefix(".") && !f.hasPrefix("_") && f != BotAdmin.coordinatorKey + ".md" {
                let key = String(f.dropLast(3))
                guard AssistFiles.validKey(key) else { continue }
                let p = (dir as NSString).appendingPathComponent(f)
                guard let t = try? String(contentsOfFile: p, encoding: .utf8) else { continue }
                var m = migrated(key: key, text: t, known: known)
                // 覆盖文件里名字、职责还是旧版内置原样的，算没改过：换成现在内置的（这样没改过的覆盖文件迁完会和内置一样，被删掉）
                if dir == BotAdmin.overrides, let bt = try? String(contentsOfFile: BotAdmin.basePath(key), encoding: .utf8) {
                    let base = BotDoc.from(key: key, text: bt)
                    var d = BotDoc.from(key: key, text: m)
                    // 负责的事项开头还是旧版内置那句：换成现在内置的，后面接着的（主人加的）照留
                    if let first = d.brief.components(separatedBy: "\n").first, BotLegacy.retired(first) {
                        d.brief = base.brief + d.brief.dropFirst(first.count)
                    } else if let old = BotLegacy.briefs.filter({ d.brief == $0 || d.brief.hasPrefix($0 + "\n") }).max(by: { $0.count < $1.count }) {
                        d.brief = base.brief + d.brief.dropFirst(old.count)
                    }
                    if BotLegacy.names.contains(d.name) && !names(except: key).contains(base.name) { d.name = base.name }
                    m = d.text
                }
                guard m != t else { continue }
                if (try? m.write(toFile: p, atomically: true, encoding: .utf8)) != nil { n += 1 }
            }
        }
        // 迁完和内置那份一样的覆盖文件不用留
        for f in (try? fm.contentsOfDirectory(atPath: BotAdmin.overrides)) ?? [] where f.hasSuffix(".md") && f != BotAdmin.coordinatorKey + ".md" {
            let key = String(f.dropLast(3))
            if let o = try? String(contentsOfFile: BotAdmin.overridePath(key), encoding: .utf8),
               let b = try? String(contentsOfFile: BotAdmin.basePath(key), encoding: .utf8), o == b {
                try? fm.removeItem(atPath: BotAdmin.overridePath(key))
            }
        }
        return n
    }
}
