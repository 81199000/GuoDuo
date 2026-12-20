import SwiftUI
import UIKit

// 专辑架首页（照音多听歌模式的 CD 架）：
// 黑玻璃台面 + 一排竖长方形「影碟盒」，中间那盒正对、两侧斜着露书脊，台面上有倒影；
// 左右滑翻盒子，点中间那盒播放（继续观看按断点续播），点两侧的盒子把它挪到中间。
// 底部一颗玻璃胶囊 = 当前分类，点开切换（继续观看 / 我的追剧 / 今日热播 …）。
// 右侧主菜单仍是系统标签栏（Duo 上是竖向玻璃胶囊），不动。

/// 架子上的一盒
struct HGShelfItem: Identifiable, Equatable {
    let series: HGSeries
    /// 盒子下面第二行：继续观看「第3集 / 共80集」，榜单用热度 / 题材
    let subtitle: String
    /// 继续观看那一行的断点（有就按它续播）
    var resume: HGCloudHistoryRow? = nil
    var id: String { series.id }
}

/// 一个分类（底部胶囊里切换）
struct HGShelfCategory: Identifiable, Hashable {
    enum Kind: Hashable { case continueWatching, favorites, rank(zone: String, board: String) }
    let id: String
    let title: String
    let icon: String
    let kind: Kind

    static let all: [HGShelfCategory] = [
        .init(id: "continue", title: "继续观看", icon: "play.circle", kind: .continueWatching),
        .init(id: "favorites", title: "我的追剧", icon: "heart", kind: .favorites),
        .init(id: "hot", title: "今日热播", icon: "flame", kind: .rank(zone: "all", board: "ranklist_hot_play_sc")),
        .init(id: "foryou", title: "为你推荐", icon: "sparkles", kind: .rank(zone: "all", board: "ranklist_hot_sc")),
        .init(id: "new", title: "新剧上线", icon: "film", kind: .rank(zone: "all", board: "ranklist_new_rank_sc")),
        .init(id: "must", title: "口碑必看", icon: "star", kind: .rank(zone: "all", board: "ranklist_must_watch")),
        .init(id: "search", title: "大家都在搜", icon: "magnifyingglass", kind: .rank(zone: "all", board: "ranklist_hot_search_sc")),
        .init(id: "chase", title: "正在追更", icon: "clock.arrow.circlepath", kind: .rank(zone: "all", board: "ranklist_chase_update")),
        .init(id: "human", title: "真人剧热播", icon: "person.2", kind: .rank(zone: "human", board: "human_hot_play")),
        .init(id: "comic", title: "漫剧推荐", icon: "paintpalette", kind: .rank(zone: "comic_series_rank", board: "comic_series_hot_rank")),
        .init(id: "ai", title: "AI剧推荐", icon: "wand.and.stars", kind: .rank(zone: "ai_playlet", board: "ai_playlet_hot_sc")),
        .init(id: "season", title: "系列剧新季", icon: "square.stack.3d.up", kind: .rank(zone: "series_album", board: "series_album_new_rank")),
        .init(id: "followed", title: "收藏最多", icon: "bookmark", kind: .rank(zone: "all", board: "ranklist_followed")),
        .init(id: "prestige", title: "臻果精选", icon: "crown", kind: .rank(zone: "all", board: "ranklist_prestige")),
    ]
}

/// 台面主色：首页算出来，根视图拿去把右侧竖向标签栏底下也铺成同一块台面（Duo 上内容区不含标签栏那一条）
@MainActor @Observable
final class HGShelfTint {
    static let shared = HGShelfTint()
    var color: Color = Color(white: 0.3)
}

/// 黑玻璃台面：近黑底 + 中间那盒封面主色当「玻璃里的光」，上沿极淡白光、底下压暗（音多听歌模式同款）
struct HGShelfBackdrop: View {
    let tint: Color
    var body: some View {
        GeometryReader { geo in
            let r = max(geo.size.width, geo.size.height)
            ZStack {
                Color(white: 0.025)
                RadialGradient(colors: [tint.opacity(0.55), tint.opacity(0.16), .clear],
                               center: UnitPoint(x: 0.5, y: 0.22), startRadius: 0, endRadius: r * 0.75)
                RadialGradient(colors: [tint.opacity(0.2), .clear],
                               center: UnitPoint(x: 0.5, y: 1.05), startRadius: 0, endRadius: r * 0.6)
                LinearGradient(colors: [tint.opacity(0.12), .clear, tint.opacity(0.12)], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 几何（竖长方形盒子版 CD 架）

struct HGShelfGeometry: Equatable {
    static let sideAngle: Double = 60
    static let firstGap: CGFloat = 0.82
    static let step: CGFloat = 0.27
    static let perspective: CGFloat = 0.22
    /// 盒子厚度（按盒宽算）
    static let depth: CGFloat = 0.085

    let w: CGFloat
    let h: CGFloat
    let center: CGPoint
    let reach: Int

    init(size: CGSize, top: CGFloat, below: CGFloat) {
        // 盒子竖 3:4；高度先让出上下（字幕、按钮、分类胶囊），再按屏宽封顶
        let fitH = size.height - top - below
        h = max(120, min(fitH, size.height * 0.56, size.width * 0.56 / 0.75))
        w = h * 0.75
        // 盒子 + 下面那块在可用高度里上下居中（屏高有富余时不全挤在上面）
        let spare = max(0, fitH - h)
        center = CGPoint(x: size.width / 2, y: top + spare * 0.45 + h / 2)
        let slots = (size.width / 2 / w - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    var thickness: CGFloat { max(5, w * Self.depth) }
    /// 手指走多远挪一盒
    var pitch: CGFloat { max(40, w * 0.55) }

    func x(_ d: CGFloat) -> CGFloat {
        let near = min(1, max(-1, d))
        // 离中间越近挪得越慢（1.3 次方）：盒子还没转过来时不往邻居身上撞，翻页全程互不相碰
        let ease = CGFloat(pow(Double(abs(near)), 1.3)) * (near < 0 ? -1 : 1)
        return (ease * Self.firstGap + (d - near) * Self.step) * w
    }

    func angle(_ d: CGFloat) -> Double {
        let near = min(1, max(-1, d))
        let t = min(1, abs(near) / 0.4)
        let ease = t * t * (3 - 2 * t)
        let centered = 1 - abs(near)
        // 中间那盒微微侧一点，露出一丝盒子厚度（不死板正对）
        let rest = -12 * Double(centered * centered)
        return -Double(near < 0 ? -ease : ease) * Self.sideAngle + rest
    }

    func dimming(_ d: CGFloat) -> Double {
        let a = abs(d)
        return Double(min(0.45, min(1, a) * 0.12 + max(0, a - 1) * 0.05))
    }

    private func pose(_ d: CGFloat) -> CATransform3D {
        var persp = CATransform3DIdentity
        persp.m34 = -Self.perspective / w
        let rot = CATransform3DMakeRotation(angle(d) * .pi / 180, 0, 1, 0)
        return CATransform3DConcat(rot, persp)
    }

    /// 封面那一面（视图 = w × h，左上角起）
    func transform(_ d: CGFloat) -> CATransform3D {
        let a = CATransform3DMakeTranslation(-w / 2, -h / 2, 0)
        let b = CATransform3DMakeTranslation(w / 2, h / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(a, pose(d)), b)
    }

    /// 书脊那一面（视图 = 厚度 × h）：竖在靠外那条边上，往后伸一个厚度
    func spineTransform(_ d: CGFloat) -> CATransform3D {
        let t = thickness
        let outer: CGFloat = angle(d) > 0 ? -1 : 1
        var m = CATransform3DMakeTranslation(-t / 2, -h / 2, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(outer * .pi / 2, 0, 1, 0))
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(outer * w / 2, 0, -t / 2))
        m = CATransform3DConcat(m, pose(d))
        return CATransform3DConcat(m, CATransform3DMakeTranslation(w / 2, h / 2, 0))
    }

    func spineFacing(_ d: CGFloat) -> CGFloat { CGFloat(abs(sin(angle(d) * .pi / 180))) }

    func visible(_ position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let c = min(count - 1, max(0, Int(position.rounded())))
        return max(0, c - reach)..<min(count, c + reach + 1)
    }
}

// MARK: - 首页

struct HGShelfHome: View {
    @State private var model = HGHomeModel.shared
    @State private var library = HGLibrary.shared
    @AppStorage("hg.shelf.category") private var categoryID = ""
    @State private var cloud: [HGCloudHistoryRow] = []
    @State private var cloudFavorites: [HGSeries] = []
    @State private var accountLoaded = false
    @State private var position: CGFloat = 0
    @State private var dragOrigin: CGFloat?
    @State private var tint: Color = Color(white: 0.3)
    @State private var playing: HGPlayerRequest?
    @State private var openSeries: HGSeries?
    @State private var busy = false

    private var category: HGShelfCategory {
        if let c = HGShelfCategory.all.first(where: { $0.id == categoryID }) { return c }
        // 没选过：有观看记录先给继续观看，没有给今日热播
        return continueItems.isEmpty ? HGShelfCategory.all[2] : HGShelfCategory.all[0]
    }

    private var items: [HGShelfItem]? {
        switch category.kind {
        case .continueWatching:
            let rows = continueItems
            if rows.isEmpty && !accountLoaded { return nil }
            return rows.map { r in
                let ep = max(1, r.vid_index)
                return HGShelfItem(series: r.series, subtitle: r.total.map { "看到第\(ep)集 / 共\($0)集" } ?? "看到第\(ep)集", resume: r)
            }
        case .favorites:
            var seen = Set<String>()
            let list = (library.favorites + cloudFavorites).filter { seen.insert($0.id).inserted }
            if list.isEmpty && !accountLoaded { return nil }
            let watched = watchedEpisodes
            return list.map { s in
                HGShelfItem(series: s, subtitle: watched[s.id].map { "看到第\($0)集" } ?? (s.episode_count.map { "共\($0)集" } ?? "追剧中"))
            }
        case let .rank(zone, board):
            guard let list = model.rows["\(zone)|\(board)"] else { return nil }
            return list.map { s in
                let tags = (s.tags ?? []).prefix(2).joined(separator: " · ")
                return HGShelfItem(series: s, subtitle: s.heat ?? (tags.isEmpty ? (s.episode_count.map { "共\($0)集" } ?? "") : tags))
            }
        }
    }

    private var selected: Int {
        let n = items?.count ?? 0
        guard n > 0 else { return 0 }
        return min(n - 1, max(0, Int(position.rounded())))
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let top = max(geo.safeAreaInsets.top, 20) + 28
            // 盒子下面：倒影 + 两行字 + 按钮 + 分类胶囊
            let below: CGFloat = 40 + 60 + 54 + 62 + 16
            let g = HGShelfGeometry(size: size, top: top, below: below)
            ZStack(alignment: .top) {
                if let items {
                    if items.isEmpty {
                        emptyState.frame(width: size.width, height: g.center.y + g.h / 2)
                    } else {
                        HGShelfStage(position: position, items: items, geo: g)
                            .frame(width: size.width, height: size.height, alignment: .topLeading)
                            .allowsHitTesting(false)
                            .id(category.id)
                            .transition(.opacity)
                        caption(items, g: g)
                    }
                } else {
                    ProgressView().tint(.white)
                        .frame(width: size.width, height: g.center.y + g.h / 2)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(drag(g))
            .simultaneousGesture(SpatialTapGesture().onEnded { tap($0.location, g: g) })
            .overlay(alignment: .bottom) { categoryCapsule.padding(.bottom, 14) }
            .ignoresSafeArea(.container, edges: .top)
            .background { HGShelfBackdrop(tint: tint) }
        }
        .environment(\.colorScheme, .dark)
        .toolbarVisibility(.hidden, for: .navigationBar)
        // 标签栏不垫底色：黑玻璃台面一直铺到底，标签栏玻璃透出台面
        .toolbarBackgroundVisibility(.hidden, for: .tabBar)
        .navigationTitle("首页")
        .task { await loadAccount() }
        .task(id: category.id) { await loadCategory() }
        .task(id: items?.indices.contains(selected) == true ? items?[selected].id : nil) { await loadTint() }
        .onChange(of: category.id) { _, _ in position = 0 }
        .navigationDestination(item: $openSeries) { HGDetailView(series: $0) }
        .hgPresentsPlayer($playing)
        .accessibilityIdentifier("hg.shelf")
    }

    // MARK: 台面

    // MARK: 盒子下面：剧名 / 副标题 / 播放 + 详情

    @ViewBuilder private func caption(_ items: [HGShelfItem], g: HGShelfGeometry) -> some View {
        let it = items[selected]
        VStack(spacing: 6) {
            Text(it.series.series_title)
                .font(.system(size: 19, weight: .bold)).foregroundStyle(.white)
                .lineLimit(1)
            Text(it.subtitle.isEmpty ? " " : it.subtitle)
                .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
            HStack(spacing: 12) {
                Button { Task { await play(it) } } label: {
                    Label(it.resume.map { "续播第\(max(1, $0.vid_index))集" } ?? "播放", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 20).frame(height: 42)
                        .foregroundStyle(.black)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy || it.series.upcoming == true)
                .opacity(it.series.upcoming == true ? 0.4 : 1)
                .accessibilityIdentifier("hg.shelf.play")
                Button { openSeries = it.series } label: {
                    Label("详情", systemImage: "info.circle")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 18).frame(height: 42)
                        .ddGlassCapsule()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.shelf.detail")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: max(200, g.center.x * 2 - 48))
        .padding(.top, g.center.y + g.h / 2 + 40)
        .animation(.easeOut(duration: 0.18), value: it.id)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: category.icon).font(.system(size: 34)).foregroundStyle(.white.opacity(0.5))
            Text(category.kind == .continueWatching ? "还没有看过的剧" : category.kind == .favorites ? "还没有追的剧" : "这一架暂时是空的")
                .font(.subheadline).foregroundStyle(.white.opacity(0.6))
        }
    }

    // MARK: 底部分类胶囊

    private var categoryCapsule: some View {
        Menu {
            ForEach(HGShelfCategory.all) { c in
                Button { withAnimation(.easeInOut(duration: 0.25)) { categoryID = c.id } } label: {
                    Label(c.title, systemImage: c.id == category.id ? "checkmark" : c.icon)
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: category.icon).font(.system(size: 15, weight: .semibold))
                Text(category.title).font(.system(size: 16, weight: .semibold))
                if let n = items?.count, n > 0 {
                    Text("\(selected + 1)/\(n)").font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20).frame(height: 48)
            .contentShape(Capsule())
            .ddGlassCapsule()
        }
        .accessibilityIdentifier("hg.shelf.category")
    }

    // MARK: 手势

    private func drag(_ g: HGShelfGeometry) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { v in
                guard abs(v.translation.width) > abs(v.translation.height) || dragOrigin != nil else { return }
                let n = CGFloat(max(1, items?.count ?? 1))
                if dragOrigin == nil { dragOrigin = position }
                var p = (dragOrigin ?? 0) - v.translation.width / g.pitch
                // 越过两头带阻尼
                if p < 0 { p *= 0.25 } else if p > n - 1 { p = n - 1 + (p - n + 1) * 0.25 }
                position = p
            }
            .onEnded { v in
                guard let origin = dragOrigin else { return }
                dragOrigin = nil
                let n = max(1, items?.count ?? 1)
                // 预测落点只信一半，轻轻一甩不至于飞出去十几盒
                let dx = v.translation.width + (v.predictedEndTranslation.width - v.translation.width) * 0.5
                let target = min(CGFloat(n - 1), max(0, (origin - dx / g.pitch).rounded()))
                withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { position = target }
            }
    }

    private func tap(_ p: CGPoint, g: HGShelfGeometry) {
        guard let items, !items.isEmpty else { return }
        // 只认盒子那一条
        guard abs(p.y - g.center.y) < g.h / 2 + 10 else { return }
        let base = CGFloat(selected)
        var best: (i: Int, dist: CGFloat)?
        for i in g.visible(base, count: items.count) {
            let cx = g.center.x + g.x(CGFloat(i) - base)
            let dist = abs(cx - p.x)
            if best == nil || dist < best!.dist { best = (i, dist) }
        }
        guard let b = best else { return }
        if b.i == selected {
            Task { await play(items[b.i]) }
        } else {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { position = CGFloat(b.i) }
        }
    }

    // MARK: 数据

    private var continueItems: [HGCloudHistoryRow] {
        let local = library.history.map { p in
            HGCloudHistoryRow(series_id: p.series.id, series_title: p.series.series_title, cover: p.series.cover,
                              episode_id: "", vid_index: p.episodeIndex + 1, currentTime: p.position,
                              total: p.series.episode_count, updatedAt: p.updatedAt.timeIntervalSince1970 * 1000)
        }
        var best: [String: HGCloudHistoryRow] = [:]
        for r in cloud + local {
            if let old = best[r.series_id], (old.updatedAt ?? 0) >= (r.updatedAt ?? 0) {
                if (old.cover ?? "").isEmpty, let c = r.cover, !c.isEmpty { best[r.series_id] = old.with(cover: c) }
                continue
            }
            best[r.series_id] = r
        }
        return Array(best.values.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }.prefix(30))
    }

    private var watchedEpisodes: [String: Int] {
        var best: [String: (idx: Int, at: Double)] = [:]
        for r in cloud { best[r.series_id] = (max(1, r.vid_index), r.updatedAt ?? 0) }
        for p in library.history {
            let at = p.updatedAt.timeIntervalSince1970 * 1000
            if let old = best[p.series.id], old.at >= at { continue }
            best[p.series.id] = (p.episodeIndex + 1, at)
        }
        return best.mapValues(\.idx)
    }

    private func loadAccount() async {
        defer { accountLoaded = true }
        guard (try? await HGAPI.accountStatus())?.signedIn == true else { cloud = []; cloudFavorites = []; return }
        async let h = try? HGAPI.cloudHistoryAll()
        async let f = try? HGAPI.cloudFavorites()
        cloud = await h ?? []
        cloudFavorites = (await f ?? []).map(\.series)
    }

    private func loadCategory() async {
        if case let .rank(zone, board) = category.kind { await model.load(zone, board) }
    }

    private func loadTint() async {
        guard let items, items.indices.contains(selected), let url = items[selected].series.coverURL else { return }
        try? await Task.sleep(for: .milliseconds(120))   // 连翻时只取停下来那盒
        if let c = await HGHeroTint.color(url), !Task.isCancelled {
            withAnimation(.easeInOut(duration: 0.6)) { tint = c; HGShelfTint.shared.color = c }
        }
    }

    private func play(_ it: HGShelfItem) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        guard let d = try? await HGAPI.detail(it.series.id), !d.episodes.isEmpty else { openSeries = it.series; return }
        var s = it.series
        s.episode_count = d.episodes.count
        if (s.cover ?? "").isEmpty { s.cover = d.cover }
        if (s.description ?? "").isEmpty { s.description = d.description }
        if let r = it.resume {
            // 云端记录按分集编号定位；本机记录按集序号续进度
            let byVid = r.episode_id.isEmpty ? nil : d.episodes.firstIndex { $0.vid == r.episode_id }
            let idx = byVid ?? min(d.episodes.count - 1, max(0, r.vid_index - 1))
            let exact = byVid != nil || (r.episode_id.isEmpty && idx == r.vid_index - 1)
            playing = HGPlayerRequest(series: s, episodes: d.episodes, index: idx, startAt: exact ? r.currentTime : 0)
            return
        }
        let p = library.progress(for: s.id)
        let i = min(d.episodes.count - 1, p?.episodeIndex ?? 0)
        playing = HGPlayerRequest(series: s, episodes: d.episodes, index: i, startAt: p?.position ?? 0)
    }
}

// MARK: - 台面上那排盒子（position 可动画：松手后整排平滑滑到位）

struct HGShelfStage: View, Animatable {
    var position: CGFloat
    let items: [HGShelfItem]
    let geo: HGShelfGeometry

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        let g = geo
        let _ = HGShelfHaptics.shared.pass(Int(position.rounded()))
        ZStack(alignment: .topLeading) {
            ForEach(Array(g.visible(position, count: items.count)), id: \.self) { i in
                let d = CGFloat(i) - position
                let it = items[i]
                ZStack(alignment: .topLeading) {
                    HGShelfCover(url: it.series.coverURL, w: g.w, h: g.h, dim: g.dimming(d))
                        .projectionEffect(ProjectionTransform(g.transform(d)))
                    if g.spineFacing(d) > 0.035 {
                        HGShelfSpine(url: it.series.coverURL, title: it.series.series_title, t: g.thickness, h: g.h)
                            .overlay(Color.black.opacity(0.32 * Double(1 - g.spineFacing(d))))
                            .projectionEffect(ProjectionTransform(g.spineTransform(d)))
                    }
                }
                .frame(width: g.w, height: g.h, alignment: .topLeading)
                // 黑玻璃台面上的倒影：同样的变形上下翻过来贴在下沿，越往下越淡
                .background(alignment: .bottom) {
                    HGShelfCover(url: it.series.coverURL, w: g.w, h: g.h, dim: g.dimming(d))
                        .projectionEffect(ProjectionTransform(g.transform(d)))
                        .frame(width: g.w, height: g.h, alignment: .topLeading)
                        .scaleEffect(x: 1, y: -1)
                        .mask(alignment: .top) {
                            LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                                   .init(color: .black.opacity(0.22), location: 0.18),
                                                   .init(color: .black.opacity(0.05), location: 0.4),
                                                   .init(color: .clear, location: 0.6)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(width: g.w * 8, height: g.h)
                        }
                        .offset(y: g.h + 1)
                }
                .offset(x: g.center.x - g.w / 2 + g.x(d), y: g.center.y - g.h / 2)
                .zIndex(-Double(abs(d)) + Double(d) * 1e-4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(it.series.series_title)
                .accessibilityIdentifier("hg.shelf.box")
            }
        }
    }
}

/// 盒子正面：封面铺满 + 影碟盒的塑料感（左侧铰链条、斜向覆膜反光、细边）
struct HGShelfCover: View {
    let url: URL?
    let w: CGFloat
    let h: CGFloat
    var dim: Double = 0

    var body: some View {
        ZStack(alignment: .leading) {
            HGCachedImage(url: url) {
                Rectangle().fill(Color(white: 0.16)).overlay(Image(systemName: "film").foregroundStyle(.white.opacity(0.3)))
            }
            .frame(width: w, height: h)
            .clipped()
            // 铰链条：盒子左边一道压暗 + 一条高光
            LinearGradient(colors: [.black.opacity(0.45), .white.opacity(0.10), .black.opacity(0.12), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: w * 0.075)
            // 覆膜反光：左上一道斜光
            LinearGradient(stops: [.init(color: .white.opacity(0.20), location: 0),
                                   .init(color: .white.opacity(0.04), location: 0.35),
                                   .init(color: .clear, location: 0.5),
                                   .init(color: .black.opacity(0.12), location: 1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(dim)
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
    }
}

/// 书脊：封面拉伸压暗当底色，竖排剧名，两条棱一亮一暗
struct HGShelfSpine: View {
    let url: URL?
    let title: String
    let t: CGFloat
    let h: CGFloat

    var body: some View {
        ZStack {
            HGCachedImage(url: url) { Color(white: 0.3) }
                .frame(width: t, height: h)
                .blur(radius: 2)
                .clipped()
            Color.black.opacity(0.45)
            Text(title)
                .font(.system(size: max(6, t * 0.5), weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .fixedSize()
                .frame(width: h - t * 2, alignment: .leading)
                .rotationEffect(.degrees(90))
                .frame(width: t, height: h - t * 2)
            HStack(spacing: 0) {
                Color.white.opacity(0.18).frame(width: 0.7)
                Spacer(minLength: 0)
                Color.black.opacity(0.4).frame(width: 0.7)
            }
        }
        .frame(width: t, height: h)
        .clipped()
    }
}

/// 翻盒子的震动：每过一盒一下短促的 rigid
@MainActor
final class HGShelfHaptics {
    static let shared = HGShelfHaptics()
    private let tick = UIImpactFeedbackGenerator(style: .rigid)
    private var last: Int?
    private var lastAt: CFTimeInterval = 0

    func pass(_ index: Int) {
        guard let prev = last else { last = index; tick.prepare(); return }
        guard index != prev else { return }
        last = index
        let now = CACurrentMediaTime()
        guard now - lastAt > 0.033 else { return }
        lastAt = now
        tick.impactOccurred(intensity: 0.9)
        tick.prepare()
    }
}
