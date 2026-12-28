import Foundation

/// 互联网档案馆（archive.org）的影片合集：只列上传者标了公版的，按题材分类，点播 MP4
enum HGArchive {
    static let kinds: [HGVodSite.Kind] = [
        ("sci-fi", "科幻片"), ("action", "动作片"), ("comedy", "喜剧片"), ("horror", "恐怖片"), ("western", "西部片"),
        ("film noir", "黑色电影"), ("mystery", "悬疑片"), ("drama", "剧情片"), ("war", "战争片"), ("adventure", "冒险片")
    ].map { HGVodSite.Kind(id: $0.0, name: $0.1) }
    private static let size = 40

    /// https://archive.org/details/合集名
    static func collection(_ api: String) -> String? {
        guard let u = URL(string: api), let h = u.host()?.lowercased(), h == "archive.org" || h == "www.archive.org" else { return nil }
        let p = u.path.split(separator: "/")
        guard p.count == 2, p[0] == "details", p[1].range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else { return nil }
        return String(p[1])
    }

    static func list(_ collection: String, site: String, kind: String?, page: Int, search: String) async throws -> HGVodPage {
        var q = "collection:\(collection) AND mediatype:movies AND licenseurl:*publicdomain*"
        if let kind, !kind.isEmpty { q += " AND subject:\"\(kind)\"" }
        if !search.isEmpty {
            let words = search.split { !$0.isLetter && !$0.isNumber }.map { "\"\($0)\"" }
            guard !words.isEmpty else { return HGVodPage() }
            q += " AND title:(\(words.joined(separator: " AND ")))"
        }
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [("q", q), ("rows", "\(size)"), ("page", "\(page)"), ("output", "json"), ("sort[]", "downloads desc"),
                        ("fl[]", "identifier"), ("fl[]", "title"), ("fl[]", "year")].map { URLQueryItem(name: $0.0, value: $0.1) }
        let r = try await HGVodNet.get(c.url!, timeout: 25)
        guard let o = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any], let resp = o["response"] as? [String: Any],
              let docs = resp["docs"] as? [[String: Any]] else { throw HGVodError.notVod }
        var out = HGVodPage()
        out.kinds = kinds; out.page = page
        out.pages = max(1, ((resp["numFound"] as? Int ?? 0) + size - 1) / size)
        out.items = docs.compactMap { d in
            let id = HGVodAPI.str(d["identifier"]), title = text(d["title"])
            guard !id.isEmpty, !title.isEmpty else { return nil }
            var i = HGVodItem(site: site, vod: id, title: title)
            i.cover = URL(string: "https://archive.org/services/img/\(id)")
            i.year = HGVodAPI.str(d["year"])
            return i
        }
        return out
    }

    static func detail(_ item: HGVodItem) async throws -> HGVodItem {
        guard let u = URL(string: "https://archive.org/metadata/\(item.vod)") else { throw HGVodError.address }
        let r = try await HGVodNet.get(u, timeout: 25)
        guard let o = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any], let files = o["files"] as? [[String: Any]] else { throw HGVodError.notVod }
        // 同一部片常有几种清晰度：每种当一条线路，清楚的在前
        var groups: [String: [HGVodEpisode]] = [:]
        for f in files.sorted(by: { HGVodAPI.str($0["name"]).localizedStandardCompare(HGVodAPI.str($1["name"])) == .orderedAscending }) {
            let name = HGVodAPI.str(f["name"]), low = name.lowercased()
            guard low.hasSuffix(".mp4") || low.hasSuffix(".m4v"), HGVodAPI.str(f["private"]) != "true" else { continue }
            let url = URL(string: "https://archive.org/download")!.appending(path: item.vod).appending(path: name)
            let format = HGVodAPI.str(f["format"])
            let line = format.hasPrefix("512Kb") ? "流畅" : format.lowercased().hasPrefix("h.264") ? "清晰" : "原始文件"
            groups[line, default: []].append(HGVodEpisode(name: ((name as NSString).lastPathComponent as NSString).deletingPathExtension, url: url))
        }
        var out = item
        out.lines = ["清晰", "原始文件", "流畅"].compactMap { n in groups[n].map { HGVodLine(name: n, episodes: $0) } }
        guard !out.lines.isEmpty else { throw HGVodError.noFile }
        out.blurb = HGVodAPI.plain(text((o["metadata"] as? [String: Any])?["description"]))
        return out
    }

    private static func text(_ v: Any?) -> String { (v as? [Any]).map { $0.map(HGVodAPI.str).joined(separator: "\n") } ?? HGVodAPI.str(v) }
}
