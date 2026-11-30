import Foundation
import CoreFoundation

enum HGHuangdouContract {
    typealias JSON = [String: Any]
    struct Title: Identifiable {
        let raw: JSON
        var id: String { raw["id"] as? String ?? "" }
        var name: String { raw["title"] as? String ?? raw["name"] as? String ?? id }
    }
    struct Episode: Identifiable {
        let raw: JSON
        var id: String { raw["id"] as? String ?? "" }
        var number: Int { raw["currentEpisode"] as? Int ?? 0 }
        var locked: Bool {
            // The pinned native Chapter model omits its false bool (`omitempty`).
            guard let flag = raw["vip"] else { return false }
            guard let value = flag as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return true }
            return value.boolValue
        }
    }
    struct Detail { let drama: JSON; let episodes: [Episode] }
    struct Plan { let url: URL; let session: String }

    static func payload(_ data: Data) throws -> JSON {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? JSON else {
            throw failure("站源响应格式不正确")
        }
        guard envelope["ok"] as? Bool == true else {
            throw failure("黄豆请求未成功，请稍后重试")
        }
        return envelope["data"] as? JSON ?? [:]
    }

    static func titles(_ data: Data) throws -> [Title] {
        let items = try payload(data)["items"] as? [JSON] ?? []
        return items.compactMap { item in
            guard let drama = item["drama"] as? JSON else { return nil }
            let title = Title(raw: drama)
            return title.id.hasPrefix("huangdou:") ? title : nil
        }
    }

    static func detail(_ data: Data) throws -> Detail {
        let value = try payload(data)
        guard let drama = value["drama"] as? JSON, let chapters = value["chapters"] as? [JSON] else {
            throw failure("站源未返回分集")
        }
        return Detail(drama: drama, episodes: chapters.map(Episode.init).filter { !$0.id.isEmpty && $0.number > 0 })
    }

    static func plan(_ value: JSON) throws -> Plan {
        guard let address = value["url"] as? String, let url = URL(string: address),
              url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let session = value["session"] as? String,
              session.range(of: "^[a-f0-9]{48}$", options: .regularExpression) != nil,
              url.path.range(of: "^/\(session)/[a-f0-9]{24}\\.(m3u8|mp4)$", options: .regularExpression) != nil else {
            throw failure("站源未返回有效的播放会话")
        }
        return Plan(url: url, session: session)
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "GuoDuo.Huangdou", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
