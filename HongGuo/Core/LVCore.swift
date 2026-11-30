import Foundation

/// 绿果 lvguo-core（Rust 单文件核心）：红果的全集列表、取流、CENC 解密都交给它。
/// 核心内置本地媒体服务（127.0.0.1），`play` 返回的 mediaUrl 已经是解密好的 MP4，支持 Range。
/// lvguo_call 是阻塞调用，统一放到后台队列；核心出错时由调用方退回旧 JS 核心。
final class LVCore: @unchecked Sendable {
    static let shared = LVCore()

    private let queue = DispatchQueue(label: "lv.core", qos: .userInitiated, attributes: .concurrent)
    private let initLock = NSLock()
    private var ready = false
    private(set) var version = ""
    private(set) var mediaBase = ""

    private init() {}

    private func ensureInit() throws {
        initLock.lock(); defer { initLock.unlock() }
        if ready { return }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lvguo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 核心只随安装包更新，不从上游作者的服务器拉热更新
        let cfg: [String: Any] = ["dataDir": dir.path, "hostKind": "ios", "updateMode": "disabled"]
        let r = try Self.parse(Self.take(lvguo_init(Self.json(cfg))))
        let data = r as? [String: Any] ?? [:]
        version = data["version"] as? String ?? ""
        mediaBase = data["mediaBaseUrl"] as? String ?? ""
        ready = true
        HGTrace.log("lvcore 就绪 \(version)")
    }

    func call(_ action: String, _ params: [String: Any] = [:]) async throws -> Any {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    try self.ensureInit()
                    let raw = Self.take(lvguo_call(action, Self.json(params)))
                    cont.resume(returning: try Self.parse(raw))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    // MARK: - 业务

    /// 全集列表（官网只给前 3 集时，核心走 App 详情拿全集）
    func detail(_ sid: String) async throws -> HGDetail {
        let r = try await call("detail", ["id": sid]) as? [String: Any]
        guard let d = r?["detail"] as? [String: Any] else { throw HGError.message("剧集详情无效") }
        let eps = (d["episodes"] as? [[String: Any]] ?? []).enumerated().compactMap { i, e -> HGEpisode? in
            guard let vid = Self.str(e["vid"]), !vid.isEmpty else { return nil }
            return HGEpisode(vid: vid, number: (e["index"] as? Int) ?? i + 1, locked: nil)
        }
        guard !eps.isEmpty else { throw HGError.message("分集列表为空") }
        return HGDetail(series_id: Self.str(d["id"]) ?? sid, series_title: Self.str(d["title"]) ?? "未命名短剧",
                        cover: Self.str(d["cover"]), description: Self.str(d["intro"]), episodes: eps)
    }

    /// 取流：每档清晰度一个本地解密流地址（核心按 Range 边下边解）
    func source(_ vid: String) async throws -> HGSource {
        let r = try await call("play", ["vid": vid, "q": "1080p"]) as? [String: Any]
        guard let r, let media = r["mediaUrl"] as? String, var comps = URLComponents(string: media) else {
            throw HGError.message("取流失败")
        }
        let gears = r["gears"] as? [[String: Any]] ?? []
        var variants: [HGVariant] = gears.compactMap { g in
            guard let def = g["definition"] as? String else { return nil }
            comps.queryItems = [URLQueryItem(name: "q", value: def)]
            guard let url = comps.url?.absoluteString else { return nil }
            let codec = (g["codec"] as? String ?? "h265").lowercased()
            return HGVariant(url: url, contentKey: nil, codec: codec == "h265" ? "hevc" : codec, quality: def,
                             userAgent: "", referer: "", width: g["width"] as? Int, height: g["height"] as? Int, bitrate: nil)
        }
        if variants.isEmpty {
            variants = [HGVariant(url: media, contentKey: nil, codec: "hevc", quality: r["definition"] as? String ?? "",
                                  userAgent: "", referer: "", width: r["width"] as? Int, height: r["height"] as? Int, bitrate: nil)]
        }
        return HGSource(vid: vid, variants: variants, width: r["width"] as? Int, height: r["height"] as? Int)
    }

    // MARK: - C 桥

    private static func json(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        defer { lvguo_free(p) }
        return String(cString: p)
    }

    private static func parse(_ raw: String) throws -> Any {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            throw HGError.message("核心返回无效数据")
        }
        if obj["ok"] as? Bool == true { return obj["data"] ?? NSNull() }
        throw HGError.js(obj["error"] as? String ?? "核心错误", code: obj["code"] as? String ?? "LVCORE")
    }

    private static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}
