#if DEBUG
import Foundation

enum HGCMSProbe {
    struct Source: Identifiable, Sendable {
        let id: String
        let name: String
        let endpoint: String
    }

    // Catalog endpoints from tvbox-desktop's samples/public-sources.json.
    static let sources: [Source] = [
        .init(id: "ffzy", name: "非凡资源", endpoint: "https://api.ffzyapi.com/api.php/provide/vod"),
        .init(id: "lzi", name: "量子资源", endpoint: "https://cj.lziapi.com/api.php/provide/vod"),
        .init(id: "dyttzy", name: "电影天堂资源", endpoint: "https://caiji.dyttzyapi.com/api.php/provide/vod"),
        .init(id: "guangsu", name: "光速资源", endpoint: "https://api.guangsuapi.com/api.php/provide/vod"),
        .init(id: "subo", name: "素博资源", endpoint: "https://subocaiji.com/api.php/provide/vod")
    ]

    struct Episode: Identifiable, Sendable {
        let id: String
        let label: String
        let url: URL
    }

    struct Title: Identifiable, Sendable {
        let id: String
        let name: String
        let episodes: [Episode]
    }

    static func decode(_ data: Data) throws -> [Title] {
        struct Response: Decodable {
            struct Entry: Decodable {
                let vod_id: ID
                let vod_name: String
                let vod_play_from: String?
                let vod_play_url: String?
            }
            let list: [Entry]
        }
        return try JSONDecoder().decode(Response.self, from: data).list.map { entry in
            let lines = (entry.vod_play_from ?? "").components(separatedBy: "$$$")
            let episodes = (entry.vod_play_url ?? "").components(separatedBy: "$$$").enumerated().flatMap { index, group in
                group.split(separator: "#").enumerated().compactMap { offset, item -> Episode? in
                    let fields = item.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                    guard let address = fields.last?.trimmingCharacters(in: .whitespacesAndNewlines),
                          let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil,
                          url.user == nil, url.password == nil,
                          ["m3u8", "mp4"].contains(url.pathExtension.lowercased()) else { return nil }
                    let line = lines.indices.contains(index) && !lines[index].isEmpty ? lines[index] : "线路 \(index + 1)"
                    let name = fields.count == 2 && !fields[0].isEmpty ? String(fields[0]) : "第 \(offset + 1) 集"
                    return Episode(id: "\(index):\(offset)", label: "\(name) · \(line)", url: url)
                }
            }
            return Title(id: entry.vod_id.value, name: entry.vod_name, episodes: episodes)
        }
    }

    static func catalog(_ source: Source, query: String) async throws -> [Title] {
        guard var parts = URLComponents(string: source.endpoint) else { throw URLError(.badURL) }
        parts.queryItems = [.init(name: "ac", value: "detail"), .init(name: "pg", value: "1")]
        if !query.isEmpty { parts.queryItems?.append(.init(name: "wd", value: query)) }
        guard let url = parts.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
    }

    private struct ID: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) { value = string }
            else { value = String(try container.decode(Int64.self)) }
        }
    }
}
#endif
