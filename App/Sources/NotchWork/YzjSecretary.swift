import Foundation
import Darwin

/// 只用小灵的会话快照判断有没有变化。原始消息、引用和附件仍从自己的游标增量读取。
enum YzjSecretary: Equatable {
    case independent
    case limited
    case latest(String)

    private struct Server: Decodable {
        let pid: Int32
        let port: UInt16
        let adminToken: String
    }

    struct Status: Decodable {
        let provider: String
        let ready: Bool
        let issue: String
        let last_poll: TimeInterval

        func signal(now: Date, latest: String) -> YzjSecretary {
            guard provider == "cli" else { return .independent }
            let age = now.timeIntervalSince1970 - last_poll
            if !ready {
                let reason = issue.lowercased()
                if ["10000429", "请求过于频繁", "rate limit", "rate_limit"].contains(where: reason.contains) {
                    return .limited
                }
                return .independent
            }
            return (0...90).contains(age) ? .latest(latest) : .independent
        }
    }

    // 只允许向本机小灵请求状态，不跟随重定向，不保存凭据或响应。
    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    }()

    static func latestID(in path: String, group: String) -> String? {
        guard let db = SQLiteRO(path) else { return nil }
        let rows = db.query("""
            SELECT coalesce(nullif(json_extract(value,'$.lastMsgId'),''),json_extract(value,'$.lastMsg.msgId'))
            FROM settings WHERE key GLOB 'yzj-cli:*:group' AND substr(key,-length(?))=?
              AND json_extract(value,'$.groupType')=1 AND json_extract(value,'$.groupId')=?
            LIMIT 2
            """, [.text(":"+group+":group"), .text(":"+group+":group"), .text(group)])
        guard rows.count == 1, let id = rows[0][0].text, !id.isEmpty else { return nil }
        return id
    }

    static func probe(_ group: String) async -> YzjSecretary {
        let support = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let decoder = JSONDecoder()
        for app in ["金蝶灵基Beta", "金蝶灵基", "金蝶灵基 Beta", "金蝶灵基Devops"] {
            let root = support.appendingPathComponent(app + "/friday")
            guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for dir in dirs {
                guard !Task.isCancelled else { return .independent }
                guard let data = try? Data(contentsOf: dir.appendingPathComponent("server.json")),
                      let server = try? decoder.decode(Server.self, from: data),
                      server.pid > 0, server.port > 0, !server.adminToken.isEmpty else { continue }
                var path = [CChar](repeating: 0, count: 4096)
                guard proc_pidpath(server.pid, &path, UInt32(path.count)) > 0,
                      String(cString: path).hasSuffix(".app/Contents/Resources/bin/secretary"),
                      let id = latestID(in: dir.appendingPathComponent("secretary.db").path, group: group),
                      !Task.isCancelled,
                      let url = URL(string: "http://127.0.0.1:\(server.port)/api/yzj") else { continue }
                var request = URLRequest(url: url, timeoutInterval: 1)
                request.setValue("Bearer " + server.adminToken, forHTTPHeaderField: "Authorization")
                guard let (body, response) = try? await session.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let status = try? decoder.decode(Status.self, from: body) else { continue }
                let signal = status.signal(now: Date(), latest: id)
                if signal != .independent { return signal }
            }
        }
        return .independent
    }
}
