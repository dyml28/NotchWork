import Foundation
import CryptoKit

/// 同一事项重新提问要再提醒。自聊里只保存轮次指纹，回复时重新取工作台里的内容。
struct YzjTodo {
    let thread: String
    let quote: ChatQuote
    let title: String

    init(key: String, quote: ChatQuote, title: String) {
        let digest = SHA256.hash(data: Data(key.utf8))
        thread = "todo-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        self.quote = quote
        self.title = title
    }

    var message: String {
        let body = title + "\n" + quote.body
        return "【AI待办】" + String(thread.suffix(10)) + "\n" + ChatQuote.clip(body, 1350)
            + "\n\n引用这条消息回复主助手，例如「帮我分析」或「回复：……」。"
    }

    @MainActor static func current() -> [YzjTodo] {
        guard ProcessInfo.processInfo.environment["NOTCH_FAKE_TODO"] != "1" else { return [] }
        let store = AITodoStore.shared
        var list = store.items.filter { !store.repliedAll($0) }.map {
            YzjTodo(key: AITodoStore.sendKey($0), quote: .todo($0),
                    title: "\($0.sourceLabel) #\($0.number) · \($0.title)")
        }
        for c in Store.shared.aiBlockers {
            list.append(YzjTodo(key: "conv:\(c.id):\(c.next ?? "")", quote: .conv(c), title: "\(c.tool) · \(c.title)"))
        }
        return list
    }
}
