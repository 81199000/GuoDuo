import SwiftUI
import UIKit

// 封面墙：同一批封面两种看法——
// 上下滑的整齐墙（捏合在密铺 / 中图 / 大图三档间切换），和「随便逛逛」的无边墙（往哪个方向拖都有片，打乱顺序）。
// 停手后离中间最近的那张放大并露出片名；点一下飞到中间再进播放，长按看简介。
// 分类、片单、播放都用专辑架那一套（HGShelfHome），这里只管摆和手势。

extension HGShelfItem {
    /// 封面宽高比；只有 NAS 会告诉我们，其余都是竖封面
    var coverAspect: CGFloat? {
        guard case .nas(let i)? = external, let a = i.PrimaryImageAspectRatio, a > 0 else { return nil }
        return CGFloat(a)
    }
}

struct HGWall: UIViewRepresentable {
    /// 换分类就从头看起
    let key: String
    let items: [HGShelfItem]
    let wander: Bool
    @Binding var level: Int
    let insets: UIEdgeInsets
    let onSettle: (Int) -> Void
    let onNeedMore: () -> Void
    let open: (HGShelfItem) async -> Void
    let menu: (HGShelfItem) -> [UIAction]

    func makeUIView(context: Context) -> HGWallView { HGWallView() }
    func updateUIView(_ v: HGWallView, context: Context) {
        v.onSettle = onSettle; v.onNeedMore = onNeedMore; v.onOpen = open; v.menu = menu
        v.onLevel = { level = $0 }
        v.apply(key: key, items: items, wander: wander, level: level, insets: insets)
    }
}

final class HGWallView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    static let levels = 3

    /// 墙上的一格：整齐墙 c = 第几部；无边墙 c / r = 列 / 行（可以是负的）
    private struct Slot: Hashable { var c: Int; var r: Int }

    private struct Grid: Equatable {
        /// 无边墙的原点离滚动区左上角多远
        static let half: CGFloat = 50_000
        var wander = false
        var cell = CGSize(width: 100, height: 150)
        var gap: CGFloat = 8
        var cols = 1
        var left: CGFloat = 0
        var count = 0

        var stepX: CGFloat { cell.width + gap }
        var stepY: CGFloat { cell.height + gap }
        var contentHeight: CGFloat { max(0, CGFloat((count + cols - 1) / cols) * stepY - gap) }

        func frame(_ s: Slot) -> CGRect {
            if wander {
                // 隔列错开半格，看着是一面墙，不是表格
                let y = CGFloat(s.r) * stepY + (s.c & 1 == 0 ? 0 : stepY / 2)
                return CGRect(origin: CGPoint(x: Self.half + CGFloat(s.c) * stepX, y: Self.half + y), size: cell)
            }
            return CGRect(origin: CGPoint(x: left + CGFloat(s.c % cols) * stepX, y: CGFloat(s.c / cols) * stepY), size: cell)
        }

        func slots(in rect: CGRect) -> [Slot] {
            if wander {
                let c0 = Int(((rect.minX - Self.half) / stepX).rounded(.down)), c1 = Int(((rect.maxX - Self.half) / stepX).rounded(.down))
                return (c0...max(c0, c1)).flatMap { c -> [Slot] in
                    let shift = c & 1 == 0 ? 0 : stepY / 2
                    let r0 = Int(((rect.minY - Self.half - shift) / stepY).rounded(.down)), r1 = Int(((rect.maxY - Self.half - shift) / stepY).rounded(.down))
                    return (r0...max(r0, r1)).map { Slot(c: c, r: $0) }
                }
            }
            let a = max(0, Int((rect.minY / stepY).rounded(.down))) * cols
            let b = min(count, (Int((rect.maxY / stepY).rounded(.down)) + 1) * cols)
            return a < b ? (a..<b).map { Slot(c: $0, r: 0) } : []
        }

        func nearest(_ p: CGPoint) -> Slot? {
            slots(in: CGRect(x: p.x - stepX, y: p.y - stepY, width: stepX * 2, height: stepY * 2))
                .min { distance($0, p) < distance($1, p) }
        }
        private func distance(_ s: Slot, _ p: CGPoint) -> CGFloat { let f = frame(s); return hypot(f.midX - p.x, f.midY - p.y) }
    }

    var onSettle: (Int) -> Void = { _ in }
    var onNeedMore: () -> Void = {}
    var onOpen: (HGShelfItem) async -> Void = { _ in }
    var onLevel: (Int) -> Void = { _ in }
    var menu: (HGShelfItem) -> [UIAction] = { _ in [] }

    private let scroll = UIScrollView()
    private var key = ""
    private var items: [HGShelfItem] = []
    private var wander = false
    private var level = 1
    private var insets = UIEdgeInsets.zero
    private var landscape = false
    private var grid = Grid()
    private var laidOut = CGSize.zero
    private var tiles: [Slot: HGWallTile] = [:]
    private var spare: [HGWallTile] = []
    private var focus: Slot?
    private var reflowing = false
    private var pinching = false
    private var askedAt = (count: -1, time: CFTimeInterval(0))

    /// 无边墙：每格第一次露面时发一张，之后固定（走回头路还是那张）
    private var dealt: [Slot: Int] = [:]
    private var deck: [Int] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroll.clipsToBounds = false
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = true
        addSubview(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        scroll.addInteraction(UIContextMenuInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 数据

    func apply(key: String, items new: [HGShelfItem], wander: Bool, level: Int, insets: UIEdgeInsets) {
        let fresh = key != self.key || wander != self.wander
        let changed = new != items
        guard fresh || changed || level != self.level || insets != self.insets else { return }
        let appended = !fresh && new.count >= items.count && zip(items, new).allSatisfy { $0.id == $1.id }
        let old = items.count
        self.key = key; self.wander = wander; self.insets = insets; items = new
        if fresh {
            let known = new.prefix(60).compactMap(\.coverAspect)
            landscape = known.filter { $0 > 1 }.count * 2 > known.count
        }
        if !appended { dealt = [:]; deck = Array(new.indices).shuffled() }
        else if new.count > old { deck = (deck + Array(old..<new.count)).shuffled() }
        guard bounds.width > 0 else { self.level = level; return }
        if fresh {
            self.level = level
            restart()
        } else if level != self.level {
            // 按钮换档：以画面正中为准
            setLevel(level, at: CGPoint(x: bounds.midX, y: bounds.midY))
        } else {
            grid = makeGrid(); sizeContent()
            for (s, t) in tiles where grid.wander || s.c < items.count { fill(t, s) }
            layoutTiles()
            if focus == nil, !scroll.isDragging, !scroll.isDecelerating { settle() }
        }
    }

    private func restart() {
        focus = nil
        tiles.values.forEach(recycle); tiles = [:]
        grid = makeGrid(); sizeContent()
        scroll.setContentOffset(wander ? CGPoint(x: Grid.half + grid.cell.width / 2 - bounds.midX, y: Grid.half + grid.cell.height / 2 - bounds.midY)
                                       : CGPoint(x: 0, y: -insets.top), animated: false)
        layoutTiles()
        alpha = 0
        UIView.animate(withDuration: 0.3) { self.alpha = 1 }
        settle()
    }

    private func index(_ s: Slot) -> Int? {
        guard !items.isEmpty else { return nil }
        if !grid.wander { return items.indices.contains(s.c) ? s.c : nil }
        if let i = dealt[s] { return i }
        if deck.isEmpty { deck = Array(items.indices).shuffled() }
        // 挨着的几格别发同一部
        var near = Set<Int>()
        for c in -1...1 { for r in -1...1 { if let i = dealt[Slot(c: s.c + c, r: s.r + r)] { near.insert(i) } } }
        let at = deck.firstIndex { !near.contains($0) } ?? 0
        let i = deck.remove(at: at)
        dealt[s] = i
        return i
    }

    // MARK: 摆放

    private func makeGrid() -> Grid {
        var g = Grid()
        g.wander = wander
        g.count = items.count
        g.gap = level == 0 ? 3 : 8
        let want: CGFloat = (landscape ? [112, 190, 330] : [66, 118, 190])[level]
        let ratio: CGFloat = landscape ? 9 / 16 : 1.4
        if wander {
            g.cell = CGSize(width: want, height: (want * ratio).rounded())
        } else {
            let w = max(120, bounds.width - insets.left - insets.right)
            g.cols = max(1, Int((w / want).rounded()))
            let cw = (w - CGFloat(g.cols - 1) * g.gap) / CGFloat(g.cols)
            g.cell = CGSize(width: cw, height: (cw * ratio).rounded())
            g.left = insets.left
        }
        return g
    }

    private func sizeContent() {
        scroll.contentInset = wander ? .zero : UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        scroll.alwaysBounceVertical = true
        scroll.contentSize = wander ? CGSize(width: Grid.half * 2, height: Grid.half * 2) : CGSize(width: bounds.width, height: grid.contentHeight)
    }

    private func clamp(_ o: CGPoint) -> CGPoint {
        guard !wander else { return o }
        let top = -insets.top
        return CGPoint(x: 0, y: min(max(top, o.y), max(top, grid.contentHeight + insets.bottom - bounds.height)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0 else { return }
        let first = laidOut == .zero
        // 转屏 / 开合：原来正中那部还留在正中
        let mid = grid.nearest(CGPoint(x: scroll.contentOffset.x + laidOut.width / 2, y: scroll.contentOffset.y + laidOut.height / 2))
        let atTop = scroll.contentOffset.y <= -scroll.contentInset.top + 1
        laidOut = bounds.size
        scroll.transform = .identity
        scroll.frame = bounds
        if first { restart(); return }
        unfocus()
        grid = makeGrid(); sizeContent()
        if let mid, wander || !atTop {
            let f = grid.frame(mid)
            scroll.contentOffset = clamp(CGPoint(x: f.midX - bounds.midX, y: f.midY - bounds.midY))
        } else { scroll.contentOffset = CGPoint(x: 0, y: -insets.top) }
        layoutTiles()
        settle()
    }

    private var visible: CGRect {
        let b = CGRect(origin: scroll.contentOffset, size: bounds.size)
        // 捏小的时候四边会露空，多摆一圈
        return pinching ? b.insetBy(dx: -b.width * 0.2, dy: -b.height * 0.2) : b.insetBy(dx: -20, dy: -60)
    }

    private func layoutTiles() {
        guard !reflowing, bounds.width > 0 else { return }
        let need = grid.slots(in: visible)
        let keep = Set(need)
        for (s, t) in tiles where !keep.contains(s) {
            if focus == s { focus = nil }
            recycle(t); tiles[s] = nil
        }
        for s in need {
            guard let t = tiles[s] ?? make(s), s != focus else { continue }
            place(t, grid.frame(s))
        }
        askForMore(need)
    }

    private func place(_ t: HGWallTile, _ f: CGRect) {
        t.bounds.size = f.size
        t.center = CGPoint(x: f.midX, y: f.midY)
    }

    private func make(_ s: Slot) -> HGWallTile? {
        guard index(s) != nil else { return nil }
        let t = spare.popLast() ?? HGWallTile()
        t.isHidden = false
        if t.superview == nil { scroll.addSubview(t) }
        tiles[s] = t
        fill(t, s)
        return t
    }

    private func fill(_ t: HGWallTile, _ s: Slot) {
        guard let i = index(s), items.indices.contains(i) else { return }
        t.radius = level == 0 ? 3 : level == 1 ? 7 : 11
        t.onActivate = { [weak self] in self?.openSlot(s) }
        t.show(items[i], longest: max(grid.cell.width, grid.cell.height), cellAspect: grid.cell.width / grid.cell.height)
    }

    private func recycle(_ t: HGWallTile) {
        t.clear()
        t.isHidden = true
        spare.append(t)
    }

    private func askForMore(_ need: [Slot]) {
        let low = grid.wander ? deck.count < 24 : (need.last?.c ?? 0) >= items.count - max(12, need.count)
        let now = CACurrentMediaTime()
        guard low, askedAt.count != items.count || now - askedAt.time > 3 else { return }
        askedAt = (items.count, now)
        DispatchQueue.main.async { self.onNeedMore() }
    }

    // MARK: 滚动

    func scrollViewDidScroll(_ s: UIScrollView) { layoutTiles() }
    func scrollViewWillBeginDragging(_ s: UIScrollView) { unfocus() }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate d: Bool) { if !d { settle() } }
    func scrollViewDidEndDecelerating(_ s: UIScrollView) { settle() }
    func scrollViewDidScrollToTop(_ s: UIScrollView) { settle() }
    func scrollViewWillEndDragging(_ s: UIScrollView, withVelocity v: CGPoint, targetContentOffset t: UnsafeMutablePointer<CGPoint>) {
        // 无边墙停下来时总有一张在正中
        guard wander, let n = grid.nearest(CGPoint(x: t.pointee.x + bounds.midX, y: t.pointee.y + bounds.midY)) else { return }
        let f = grid.frame(n)
        t.pointee = CGPoint(x: f.midX - bounds.midX, y: f.midY - bounds.midY)
    }

    private func settle() {
        guard !reflowing, !pinching, !items.isEmpty, bounds.width > 0 else { return }
        if wander { recenter() }
        let y = wander ? bounds.midY : (insets.top + bounds.height - insets.bottom) / 2
        guard let s = grid.nearest(CGPoint(x: scroll.contentOffset.x + bounds.midX, y: scroll.contentOffset.y + y)), let t = tiles[s], let i = index(s) else { return }
        if focus != s { unfocus() }
        focus = s
        scroll.bringSubviewToFront(t)
        // 密铺时放大得多一点，片名才看得清
        let k = max(1.08, min(2, 128 / grid.cell.width))
        let f = grid.frame(s), grow = f.width * (k - 1) / 2
        var dx: CGFloat = 0
        if !wander { dx = max(0, 6 - (f.minX - grow)) - max(0, f.maxX + grow - (bounds.width - 6)) }
        if grid.cell.width * k > grid.cell.width * 1.3 { t.sharpen(longest: max(grid.cell.width, grid.cell.height) * k) }
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            t.transform = CGAffineTransform(translationX: dx, y: 0).scaledBy(x: k, y: k)
            t.setFocused(true, scale: k)
        }
        DispatchQueue.main.async { self.onSettle(i) }
    }

    private func unfocus() {
        guard let s = focus else { return }
        focus = nil
        guard let t = tiles[s] else { return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            t.transform = .identity
            t.setFocused(false, scale: 1)
        }
    }

    /// 逛得太远就悄悄挪回原点附近，永远走不到边
    private func recenter() {
        let o = scroll.contentOffset
        guard abs(o.x - Grid.half) > Grid.half / 2 || abs(o.y - Grid.half) > Grid.half / 2 else { return }
        let dc = Int((o.x - Grid.half) / grid.stepX) / 2 * 2, dr = Int((o.y - Grid.half) / grid.stepY)
        func moved(_ s: Slot) -> Slot { Slot(c: s.c - dc, r: s.r - dr) }
        unfocus()
        reflowing = true
        dealt = Dictionary(uniqueKeysWithValues: dealt.map { (moved($0.key), $0.value) })
        tiles = Dictionary(uniqueKeysWithValues: tiles.map { (moved($0.key), $0.value) })
        for (s, t) in tiles { t.onActivate = { [weak self] in self?.openSlot(s) } }
        scroll.contentOffset = CGPoint(x: o.x - CGFloat(dc) * grid.stepX, y: o.y - CGFloat(dr) * grid.stepY)
        reflowing = false
        layoutTiles()
    }

    // MARK: 捏合换档

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { false }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        let p = g.location(in: self)
        switch g.state {
        case .began:
            unfocus()
            pinching = true
            scroll.isScrollEnabled = false
            layoutTiles()
        case .changed:
            guard !reflowing else { g.scale = 1; return }
            if g.scale > 1.28, level < Self.levels - 1 { step(1, g, p); return }
            if g.scale < 0.78, level > 0 { step(-1, g, p); return }
            // 到头了还捏：跟一点点，松手弹回
            let atEnd = g.scale > 1 ? level == Self.levels - 1 : level == 0
            let s = atEnd ? 1 + (g.scale - 1) * 0.25 : g.scale
            scroll.transform = around(p, min(1.4, max(0.75, s)))
        default:
            pinching = false
            scroll.isScrollEnabled = true
            guard !reflowing else { return }
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: .allowUserInteraction) {
                self.scroll.transform = .identity
            } completion: { _ in self.layoutTiles(); self.settle() }
        }
    }

    private func step(_ d: Int, _ g: UIPinchGestureRecognizer, _ p: CGPoint) {
        setLevel(level + d, at: p)
        g.scale = 1
        HGShelfHaptics.shared.tick()
        let l = level
        DispatchQueue.main.async { self.onLevel(l) }
    }

    private func around(_ p: CGPoint, _ s: CGFloat) -> CGAffineTransform {
        let d = CGPoint(x: p.x - bounds.midX, y: p.y - bounds.midY)
        return CGAffineTransform(translationX: d.x * (1 - s), y: d.y * (1 - s)).scaledBy(x: s, y: s)
    }

    /// 换档：每张封面从现在的位置和大小直接滑到新位置，手指底下那部不跑
    private func setLevel(_ new: Int, at p: CGPoint) {
        guard new != level, (0..<Self.levels).contains(new) else { return }
        unfocus()
        let old = grid, oldOffset = scroll.contentOffset, t = scroll.transform
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        func onScreen(_ s: Slot) -> CGRect {
            let f = old.frame(s).offsetBy(dx: -oldOffset.x - c.x, dy: -oldOffset.y - c.y)
            return f.applying(t).offsetBy(dx: c.x, dy: c.y)
        }
        let q = CGPoint(x: p.x - c.x, y: p.y - c.y).applying(t.inverted())
        let anchor = old.nearest(CGPoint(x: q.x + c.x + oldOffset.x, y: q.y + c.y + oldOffset.y))
        level = new
        reflowing = true
        grid = makeGrid()
        scroll.transform = .identity
        sizeContent()
        if let anchor {
            let f = grid.frame(anchor)
            scroll.contentOffset = clamp(CGPoint(x: f.midX - p.x, y: f.midY - p.y))
        }
        let o = scroll.contentOffset
        for s in grid.slots(in: visible) where tiles[s] == nil { _ = make(s) }
        UIView.performWithoutAnimation {
            for (s, tile) in tiles {
                tile.transform = .identity
                place(tile, onScreen(s).offsetBy(dx: o.x, dy: o.y))
                tile.layoutIfNeeded()
                fill(tile, s)
            }
        }
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            for (s, tile) in self.tiles { self.place(tile, self.grid.frame(s)); tile.layoutIfNeeded() }
        } completion: { _ in
            self.reflowing = false
            self.layoutTiles()
            self.settle()
        }
    }

    // MARK: 点开 / 长按

    private func slot(at p: CGPoint) -> Slot? {
        if let f = focus, let t = tiles[f], t.frame.contains(p) { return f }
        return tiles.first { $0.value.frame.contains(p) }?.key
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if let s = slot(at: g.location(in: scroll)) { openSlot(s) }
    }

    private var opening: Task<Void, Never>?

    /// 封面飞到中间等片子准备好；等的时候点空白处可以取消
    private func openSlot(_ s: Slot) {
        guard opening == nil, !reflowing, let t = tiles[s], let i = index(s), items.indices.contains(i) else { return }
        let item = items[i]
        let shade = UIControl(frame: bounds)
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        shade.alpha = 0
        shade.accessibilityLabel = "取消"
        let card = UIImageView(image: t.image)
        card.backgroundColor = UIColor(white: 0.16, alpha: 1)
        card.contentMode = .scaleAspectFill
        card.clipsToBounds = true
        card.layer.cornerRadius = 12
        card.frame = t.convert(t.bounds, to: self)
        let spin = UIActivityIndicatorView(style: .large)
        spin.color = .white
        addSubview(shade); addSubview(card); addSubview(spin)
        t.alpha = 0
        let a = t.image.map { $0.size.width / max(1, $0.size.height) } ?? grid.cell.width / grid.cell.height
        let h = min(bounds.height * 0.56, bounds.width * 0.7 / a)
        let end = CGRect(x: bounds.midX - h * a / 2, y: bounds.midY - h / 2 - 20, width: h * a, height: h)
        spin.center = CGPoint(x: end.midX, y: end.maxY + 34)
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) { card.frame = end; shade.alpha = 1 }
        let close = { [weak self] in
            self?.opening = nil
            spin.removeFromSuperview()
            shade.isUserInteractionEnabled = false
            UIView.animate(withDuration: 0.25) { card.alpha = 0; shade.alpha = 0; t.alpha = 1 } completion: { _ in card.removeFromSuperview(); shade.removeFromSuperview() }
        }
        let job = Task { [weak self] in
            // 很快就好的不闪菊花
            let slow = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { spin.startAnimating() } }
            await self?.onOpen(item)
            slow.cancel()
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { close() }
        }
        opening = job
        shade.addAction(UIAction { _ in job.cancel(); close() }, for: .touchUpInside)
    }

    func contextMenuInteraction(_ i: UIContextMenuInteraction, configurationForMenuAtLocation p: CGPoint) -> UIContextMenuConfiguration? {
        guard opening == nil, !pinching, let s = slot(at: p), let i = index(s), items.indices.contains(i) else { return nil }
        let item = items[i]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: {
            let c = UIHostingController(rootView: HGWallInfo(item: item))
            c.view.backgroundColor = UIColor(white: 0.11, alpha: 1)
            c.preferredContentSize = c.sizeThatFits(in: CGSize(width: 320, height: 520))
            return c
        }, actionProvider: { [weak self] _ in UIMenu(children: self?.menu(item) ?? []) })
    }
}

/// 长按弹出来的简介卡
private struct HGWallInfo: View {
    let item: HGShelfItem
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                HGCachedImage(url: item.series.coverURL.map(HGJellyfin.small), fit: true) { Color(white: 0.2) }
                    .frame(width: 92, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.series.series_title).font(.headline).lineLimit(3)
                    if !item.subtitle.isEmpty { Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                    if let h = item.series.heat, !h.isEmpty { Text(h).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if let d = item.series.description, !d.isEmpty {
                Text(d).font(.footnote).foregroundStyle(.secondary).lineLimit(9)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .environment(\.colorScheme, .dark)
    }
}

/// 一张封面
final class HGWallTile: UIView {
    private let back = UIImageView(), front = UIImageView()
    private let title = UILabel(), empty = UILabel()
    private let shade = CAGradientLayer()
    private var job: Task<Void, Never>?
    private var shown: (url: URL?, px: CGFloat) = (nil, 0)
    private var cellAspect: CGFloat = 1
    var onActivate: () -> Void = {}
    var image: UIImage? { front.image }
    var radius: CGFloat = 7 { didSet { layer.cornerRadius = radius } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        layer.borderWidth = 0.5
        backgroundColor = UIColor(white: 0.16, alpha: 1)
        empty.textColor = UIColor.white.withAlphaComponent(0.6)
        empty.font = .systemFont(ofSize: 11, weight: .medium)
        empty.numberOfLines = 3; empty.textAlignment = .center
        back.contentMode = .scaleAspectFill; back.alpha = 0.35
        front.contentMode = .scaleAspectFill
        shade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.85).cgColor]
        shade.opacity = 0
        title.textColor = .white
        title.numberOfLines = 2
        title.alpha = 0
        for v in [empty, back, front] { v.clipsToBounds = true; addSubview(v) }
        layer.addSublayer(shade)
        addSubview(title)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "hg.wall.tile"
    }
    required init?(coder: NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { onActivate(); return true }

    override func layoutSubviews() {
        super.layoutSubviews()
        empty.frame = bounds.insetBy(dx: 4, dy: 4)
        back.frame = bounds; front.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: bounds.height * 0.55, width: bounds.width, height: bounds.height * 0.45)
        CATransaction.commit()
        layoutTitle()
    }

    private func layoutTitle() {
        let w = bounds.width - 10
        let h = min(bounds.height * 0.45, title.sizeThatFits(CGSize(width: w, height: 200)).height)
        title.frame = CGRect(x: 5, y: bounds.height - h - 5, width: w, height: h)
    }

    func show(_ item: HGShelfItem, longest: CGFloat, cellAspect: CGFloat) {
        title.text = item.series.series_title
        empty.text = item.series.series_title
        accessibilityLabel = item.series.series_title
        self.cellAspect = cellAspect
        load(item.series.coverURL, longest)
        setNeedsLayout()
    }
    /// 放大的那张换清楚一点的图
    func sharpen(longest: CGFloat) { load(shown.url, longest) }

    /// 只解码到格子那么大：密铺时一屏上百张，按原图解码内存马上就满
    private func load(_ url: URL?, _ longest: CGFloat) {
        let need = longest * max(2, traitCollection.displayScale)
        let px: CGFloat = need <= 400 ? 400 : need <= 760 ? 760 : 1350
        if url == shown.url, px <= shown.px { return }
        if url != shown.url { set(nil) }
        shown = (url, px)
        job?.cancel()
        guard let url else { return }
        let src = px <= 760 ? HGJellyfin.small(url) : url
        if let hit = HGImageCache.shared.cachedThumb(src, longest: px) { set(hit); return }
        job = Task { [weak self] in
            let img = await HGImageCache.shared.thumb(src, longest: px)
            guard !Task.isCancelled, let self else { return }
            guard let img else { self.shown.px = 0; return }
            let first = self.front.image == nil
            self.set(img)
            if first { self.front.alpha = 0; UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { self.front.alpha = 1 } }
        }
    }

    private func set(_ img: UIImage?) {
        front.image = img
        front.alpha = 1
        // 跟格子横竖相反的图：完整放中间，后面垫一层放大的自己，不裁掉半张
        let a = img.map { $0.size.width / max(1, $0.size.height) } ?? cellAspect
        let odd = max(a / cellAspect, cellAspect / a) > 1.45
        front.contentMode = odd ? .scaleAspectFit : .scaleAspectFill
        back.image = odd ? img : nil
    }

    func setFocused(_ on: Bool, scale: CGFloat) {
        if on { title.font = .systemFont(ofSize: 13 / scale, weight: .semibold); layoutTitle() }
        title.alpha = on ? 1 : 0
        shade.opacity = on ? 1 : 0
        layer.borderColor = UIColor.white.withAlphaComponent(on ? 0.5 : 0.12).cgColor
    }

    func clear() {
        job?.cancel(); job = nil
        shown = (nil, 0)
        set(nil)
        alpha = 1
        transform = .identity
        setFocused(false, scale: 1)
    }
}
