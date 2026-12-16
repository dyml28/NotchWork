import Foundation

// MARK: - notchctl memory：记忆的查和改（写操作走 Store 里同一段代码：先查重、按主题归组、每次改动可撤销）

extension Hub {
    static func memory(_ cmd: String, _ a: [String: Any]) throws -> Any {
        let st = Store.shared
        st.reload(force: true)
        func wrap<T>(_ f: () throws -> T) throws -> T {
            do { return try f() } catch let e as MemError { throw HubError(message: e.message) }
        }
        switch cmd {
        case "groups":
            return ["groups": st.memGroups.map { g in
                ["name": g.name, "desc": g.desc ?? "", "aliases": g.aliases ?? [], "always": g.always == true, "count": st.memCount(g.name)] as [String: Any]
            }, "total": st.memories.count] as [String: Any]
        case "list":
            var l = st.memories
            if let g = str(a, "group") {
                guard let gg = Store.findGroup(st.data, g) else { throw HubError(message: "没有叫「\(g)」的记忆分组；先跑 memory groups 看有哪些") }
                l = l.filter { $0.group == gg.name }
            }
            return ["total": st.memories.count, "matched": l.count, "memories": l.prefix(int(a, "limit", 100)).map(memJSON)] as [String: Any]
        case "search":
            let q = try need(a, "q", "关键词，几个词用空格隔开")
            let l = Store.searchMemories(st.memories, q)
            return ["matched": l.count, "memories": l.prefix(int(a, "limit", 10)).map(memJSON)] as [String: Any]
        case "add":
            let g = try need(a, "group", "记到哪个分组（按主题，先跑 memory groups 看有哪些）")
            let t = try need(a, "text", "要记的内容")
            let r = try wrap { try st.addMemory(group: g, text: t, scene: str(a, "scene"), from: str(a, "from") ?? "桌宠助手",
                                                newGroup: flag(a, "new-group"), desc: str(a, "desc"), force: flag(a, "force")) }
            AssistantStore.shared.noteMemory(r.log)
            return ["memory": memJSON(r.memory), "undo": r.log]
        case "update":
            let id = try need(a, "id", "记忆编号，search / list 里的 id")
            let t = str(a, "text"), g = str(a, "group")
            // --scene 给空（或写 -）就是去掉场景
            let sc: String? = a["scene"] == nil ? nil : (a["scene"] is String ? (str(a, "scene").map { $0 == "-" ? "" : $0 } ?? "") : "")
            guard t != nil || g != nil || sc != nil else { throw HubError(message: "要改什么：--text 新的完整内容 / --scene 适用场景 / --group 分组，至少给一个") }
            let r = try wrap { try st.updateMemory(id, text: t, scene: sc, group: g, newGroup: flag(a, "new-group"), desc: str(a, "desc")) }
            if let lg = r.log { AssistantStore.shared.noteMemory(lg) }
            return ["memory": memJSON(r.memory), "changed": r.log != nil, "undo": r.log ?? ""] as [String: Any]
        case "delete":
            let id = try need(a, "id", "记忆编号")
            let r = try wrap { try st.deleteMemory(id) }
            AssistantStore.shared.noteMemory(r.log)
            return ["deleted": id, "text": r.memory.text, "undo": r.log]
        case "undo":
            let id = try need(a, "id", "改动编号（add / update / delete 返回的 undo）")
            return ["message": st.undoMemory(id)]
        default: throw unknown("memory", cmd, "groups list search add update delete undo")
        }
    }

    static func memJSON(_ m: Memory) -> [String: Any] {
        ["id": m.id, "group": m.group, "text": m.text, "scene": m.scene ?? "", "from": m.from ?? "",
         "date": String((m.updatedAt ?? m.createdAt ?? "").prefix(10))]
    }
}
