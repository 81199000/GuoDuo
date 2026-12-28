import SwiftUI

/// 专辑架上来自「我的片源」的一盒
enum HGShelfExternal: Hashable { case vod(HGVodItem), nas(HGJellyfinItem) }

/// 底部胶囊里的一组分类：果多自己的、NAS、每个影视接口各一组
struct HGShelfGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let categories: [HGShelfCategory]
}

/// 「我的片源」在首页专辑架上的分类和片单
@MainActor @Observable final class HGShelfSources {
    static let shared = HGShelfSources()
    /// 放到首页的 NAS 影库（空 = 不放）。由用户自己挑，不把整台 NAS 都摆上首页
    static let libraryKey = "hg.shelf.nas.library"

    private struct Shelf { var items: [HGShelfItem] = []; var next = 0; var more = true }
    private var shelves: [String: Shelf] = [:]
    private var errors: [String: String] = [:]
    private var genres: [String] = []
    @ObservationIgnored private var loading = Set<String>()
    @ObservationIgnored private var genreLibrary = ""

    func groups(library: String) -> [HGShelfGroup] {
        var out: [HGShelfGroup] = []
        if !library.isEmpty, HGJellyfin.shared.account != nil {
            out.append(HGShelfGroup(id: "nas", title: "NAS", categories: [HGShelfCategory(id: "nas|", title: "最近加入", icon: "externaldrive", kind: .nas(genre: ""))]
                + genres.map { HGShelfCategory(id: "nas|\($0)", title: $0, icon: "film", kind: .nas(genre: $0)) }))
        }
        for s in HGVodStore.shared.sites where s.problem == nil {
            // 电影类排前面，其余保持片源原来的顺序
            let movie = s.kinds.filter { $0.name.hasSuffix("片") || $0.name.contains("电影") }
            let rest = s.kinds.filter { !movie.contains($0) }
            out.append(HGShelfGroup(id: s.id, title: s.name, categories: [HGShelfCategory(id: "vod|\(s.id)|", title: s.firstKind, icon: "sparkles", kind: .vod(site: s.id, type: ""))]
                + (movie + rest).map { HGShelfCategory(id: "vod|\(s.id)|\($0.id)", title: $0.name, icon: movie.contains($0) ? "film" : "tv", kind: .vod(site: s.id, type: $0.id)) }))
        }
        return out
    }

    func items(_ c: HGShelfCategory) -> [HGShelfItem]? { shelves[c.id]?.items ?? (errors[c.id] == nil ? nil : []) }
    func error(_ c: HGShelfCategory) -> String? { errors[c.id] }

    /// NAS 的题材；换了影库就把旧片单清掉
    func loadGenres(_ library: String) async {
        if library != genreLibrary { genreLibrary = library; genres = []; for k in shelves.keys where k.hasPrefix("nas|") { shelves[k] = nil; errors[k] = nil } }
        guard !library.isEmpty, HGJellyfin.shared.account != nil, genres.isEmpty else { return }
        if let g = try? await HGJellyfin.shared.genres(in: library), library == genreLibrary { genres = g }
    }

    func load(_ c: HGShelfCategory) async {
        if shelves[c.id] == nil { await more(c) }
    }
    func retry(_ c: HGShelfCategory) async { errors[c.id] = nil; shelves[c.id] = nil; await more(c) }

    func more(_ c: HGShelfCategory) async {
        var s = shelves[c.id] ?? Shelf()
        guard s.more, loading.insert(c.id).inserted else { return }
        defer { loading.remove(c.id) }
        do {
            var fresh: [HGShelfItem] = []
            switch c.kind {
            case let .vod(site, type):
                guard let v = HGVodStore.shared.site(site) else { return }
                let p = try await HGVodAPI.list(v, kind: type, page: s.next + 1)
                fresh = p.items.map(Self.box)
                s.next += 1; s.more = !p.items.isEmpty && s.next < p.pages
            case let .nas(genre):
                let library = genreLibrary
                let p = try await HGJellyfin.shared.items(in: library, start: s.next, genre: genre)
                guard library == genreLibrary else { return }
                fresh = p.Items.map(Self.box)
                s.next += p.Items.count; s.more = !p.Items.isEmpty && s.next < (p.TotalRecordCount ?? 0)
            default: return
            }
            let have = Set(s.items.map(\.id))
            s.items += fresh.filter { !have.contains($0.id) }
            shelves[c.id] = s; errors[c.id] = nil
        } catch is CancellationError {} catch let e as URLError where e.code == .cancelled {} catch {
            // 已经有片了，翻页失败就留着原来的
            if s.items.isEmpty { errors[c.id] = error.localizedDescription }
        }
    }

    private static func box(_ v: HGVodItem) -> HGShelfItem {
        let s = HGSeries(series_id: v.id, series_title: v.title, cover: v.cover?.absoluteString, description: v.blurb)
        return HGShelfItem(series: s, subtitle: v.subtitle.isEmpty ? v.kind : v.subtitle, external: .vod(v))
    }
    private static func box(_ i: HGJellyfinItem) -> HGShelfItem {
        let s = HGSeries(series_id: "nas:\(i.Id)", series_title: i.title, cover: HGJellyfin.shared.poster(i)?.absoluteString, description: i.Overview)
        let rate = i.CommunityRating.map { String(format: "%.1f 分", $0) }
        return HGShelfItem(series: s, subtitle: [i.subtitle, rate].compactMap { $0 }.joined(separator: " · "), external: .nas(i))
    }
}
