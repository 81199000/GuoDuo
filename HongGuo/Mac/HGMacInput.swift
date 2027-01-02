#if targetEnvironment(macCatalyst)
import AVFoundation
import SwiftUI
import UIKit

/// 音量 / 静音：只管果多自己的声音，不动系统音量；切集、换片都沿用
@MainActor @Observable final class HGMacAudio {
    static let shared = HGMacAudio()
    var muted = UserDefaults.standard.bool(forKey: "hg.mac.muted") {
        didSet { UserDefaults.standard.set(muted, forKey: "hg.mac.muted") }
    }
    private(set) var volume = UserDefaults.standard.object(forKey: "hg.mac.volume") as? Double ?? 1
    /// 调音量顺带取消静音；拖到 0 就是没声
    func set(_ v: Double) {
        volume = min(1, max(0, v))
        UserDefaults.standard.set(volume, forKey: "hg.mac.volume")
        if muted, volume > 0 { muted = false }
    }
    func apply(to p: AVPlayer) { p.volume = Float(volume); p.isMuted = muted }
    var icon: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// 鼠标动没动、在不在窗口里、是不是停在菜单上。播放页靠它显示 / 隐藏菜单
@MainActor @Observable final class HGMacPointer: NSObject {
    static let shared = HGMacPointer()
    /// 动一下加一（最多每 0.15 秒一次，免得整页一直重画）
    private(set) var moved = 0
    private(set) var inside = false
    /// 停在胶囊 / 底部一排上：菜单先别藏
    var onChrome = false
    @ObservationIgnored private var last = CGPoint(x: -1, y: -1)
    @ObservationIgnored private var lastTick = Date.distantPast
    @ObservationIgnored private weak var window: UIWindow?

    func attach(to w: UIWindow) {
        guard window !== w else { return }
        window = w
        let h = UIHoverGestureRecognizer(target: self, action: #selector(hover(_:)))
        h.cancelsTouchesInView = false
        w.addGestureRecognizer(h)
    }
    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: move(to: g.location(in: g.view))
        default: leave()
        }
    }
    func move(to p: CGPoint) {
        if !inside { inside = true }
        // 画面自己在动时系统也会补发悬停事件，位置没变不算
        guard hypot(p.x - last.x, p.y - last.y) > 2 else { return }
        last = p
        guard Date().timeIntervalSince(lastTick) > 0.15 else { return }
        lastTick = Date()
        moved += 1
    }
    func leave() { if inside { inside = false }; if onChrome { onChrome = false } }
}

/// 触控板双指左右滑做什么
enum HGMacHorizontal: String, CaseIterable, Identifiable {
    case seek, nav
    static let key = "hg.mac.horizontal"
    static var current: Self { Self(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .seek }
    var id: String { rawValue }
    var title: String { self == .seek ? "快退 / 快进" : "选集 / 返回" }
}

/// 播放画面上的触控板手势和右键（更多）。
/// 双指左右滑 = 快退快进（或选集 / 返回）；按住 ⌥ 双指滑 = 手机上的四个双指手势；不按 ⌥ 的上下滑不接，留给跟手翻页
@MainActor final class HGMacSwipe: NSObject, UIGestureRecognizerDelegate {
    var onSeekBegan: () -> Void = {}
    var onSeekChanged: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onSeekEnded: () -> Void = {}
    var onMenu: () -> Void = {}
    enum Direction { case left, right, up, down }
    var onCommand: (Direction) -> Void = { _ in }
    private var command = false, fired = false
    private static var optionDown: Bool { CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate) }
    private var active = false
    private var carry: CGFloat = 0, last: CGFloat = 0
    private var idle: Timer?

    func attach(to v: UIView) {
        let pad = UIPanGestureRecognizer(target: self, action: #selector(swipe(_:)))
        pad.allowedScrollTypesMask = .continuous
        pad.allowedTouchTypes = []
        pad.delegate = self
        v.addGestureRecognizer(pad)
        let right = UITapGestureRecognizer(target: self, action: #selector(secondary(_:)))
        right.buttonMaskRequired = .secondary
        v.addGestureRecognizer(right)
    }
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let p = g as? UIPanGestureRecognizer, let v = g.view else { return true }
        if Self.optionDown { return true }
        var d = p.velocity(in: v)
        if abs(d.x) < 1, abs(d.y) < 1 { d = p.translation(in: v) }
        return abs(d.x) > abs(d.y) * 1.2
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }

    /// 按着 ⌥ 时先轮到这边，列表不跟着翻页
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy o: UIGestureRecognizer) -> Bool {
        g is UIPanGestureRecognizer && o.view is UIScrollView && Self.optionDown
    }

    @objc private func secondary(_ g: UITapGestureRecognizer) { onMenu() }
    @objc private func swipe(_ g: UIPanGestureRecognizer) {
        guard let v = g.view else { return }
        switch g.state {
        case .began:
            // 惯性会另起一段：没停手就接着上一段算
            if !active {
                active = true; carry = 0; fired = false
                command = Self.optionDown || HGMacHorizontal.current == .nav
                if !command { HGTrace.log("mac 双指横滑 快进快退"); onSeekBegan() }
            } else { carry += last }
            last = 0; arm()
        case .changed where command:
            // 一次滑动只认一下，惯性不重复触发
            let t = g.translation(in: v)
            if !fired, max(abs(t.x), abs(t.y)) > 50 {
                fired = true
                let d: Direction = abs(t.x) > abs(t.y) ? (t.x < 0 ? .left : .right) : (t.y < 0 ? .up : .down)
                HGTrace.log("mac 双指手势 \(d)")
                onCommand(d)
            }
            arm()
        case .changed:
            last = g.translation(in: v).x
            onSeekChanged(carry + last, v.bounds.width); arm()
        default: arm()
        }
    }
    private func arm() {
        idle?.invalidate()
        idle = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active else { return }
                self.active = false
                if !self.command { self.onSeekEnded() }
            }
        }
    }
}

/// 窗口贴合画面：只在用户捏合 / 点菜单 / 按快捷键时动。高度不变，宽度按画面比例
@MainActor enum HGMacFit {
    /// 最矮的窗口放竖版剧也差不多这么宽；胶囊和「更多」会跟着窗口缩，再窄就放不下了
    static let minWidth: CGFloat = 330
    private static let browseKey = "hg.mac.browseWidth"
    private static var lastSet: CGFloat?

    /// 菜单 / 快捷键：贴合和恢复来回切。返回给用户看的提示
    static func toggle(_ aspect: Double) -> String { run(aspect, restores: true) }
    /// 触控板：捏拢 = 贴合画面；张开 = 恢复原来的宽度（还没贴合过就先贴合）
    static func pinch(spread: Bool, _ aspect: Double) -> String {
        HGTrace.log("mac 双指捏合 \(spread ? "张开" : "捏拢")")
        return run(aspect, restores: spread)
    }
    private static func run(_ aspect: Double, restores: Bool) -> String {
        guard !HGMacWindow.isFullScreen else { return "全屏时不能调窗口" }
        guard aspect > 0.2, aspect < 4, let f = HGMacWindow.scene?.effectiveGeometry.systemFrame, f.height > 100 else { return "画面还没出来，稍后再试" }
        let d = UserDefaults.standard
        let want = clamp((f.height * aspect).rounded())
        if abs(f.width - want) < 3 {
            guard restores else { return "窗口已经贴合画面" }
            setWidth(clamp(CGFloat(d.object(forKey: browseKey) as? Double ?? 1024)), from: f)
            return "已恢复窗口宽度"
        }
        // 从竖版直接切到横版再调：窗口还是上次贴合的宽度，不能当成原来的
        if lastSet.map({ abs($0 - f.width) > 3 }) ?? true { d.set(Double(f.width), forKey: browseKey) }
        lastSet = want
        setWidth(want, from: f)
        return "窗口已贴合画面"
    }
    private static func clamp(_ w: CGFloat) -> CGFloat {
        min(max(minWidth, w), HGMacWindow.screenFrame?.width ?? .greatestFiniteMagnitude)
    }
    private static func setWidth(_ w: CGFloat, from f: CGRect) {
        // 中线不动，往两边收放；出了屏幕就往里挪
        var x = (f.midX - w / 2).rounded()
        if let s = HGMacWindow.screenFrame { x = min(max(x, s.minX), s.maxX - w) }
        HGTrace.log("mac 窗口宽 \(Int(f.width)) → \(Int(w)) 高 \(Int(f.height))")
        HGMacWindow.scene?.requestGeometryUpdate(.Mac(systemFrame: CGRect(x: x, y: f.minY, width: w, height: f.height))) { e in
            HGTrace.log("mac 窗口调宽失败 \(e.localizedDescription)")
        }
    }
}

/// 双指右滑返回，跟浏览器一样：左边滑出箭头跟着手走，滑够了变金色，松手返回；没滑够或滑回去就取消
struct HGMacSwipeBack: ViewModifier {
    /// 已经是第一页时做什么（关掉整个页面）；还有上一级就先退一级
    let onRoot: () -> Void
    @State private var progress: CGFloat = 0

    func body(content: Content) -> some View {
        let ready = progress >= 1
        content
            .background { Catcher(onRoot: onRoot) { p in
                if p == 0 { withAnimation(.easeOut(duration: 0.2)) { progress = 0 } } else { progress = p }
            } }
            .overlay(alignment: .leading) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(ready ? AnyShapeStyle(Color.black.opacity(0.85)) : AnyShapeStyle(HGShelfFont.gold))
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(ready ? AnyShapeStyle(HGShelfFont.gold) : AnyShapeStyle(Color(white: 0.22))))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                    .scaleEffect(ready ? 1.08 : 1)
                    .animation(.spring(response: 0.25, dampingFraction: 0.6), value: ready)
                    .offset(x: -70 + 90 * min(progress, 1))
                    .opacity(progress > 0 ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private struct Catcher: UIViewRepresentable {
        let onRoot: () -> Void
        let onProgress: (CGFloat) -> Void
        func makeUIView(context: Context) -> Probe { Probe() }
        func updateUIView(_ v: Probe, context: Context) { v.onRoot = onRoot; v.onProgress = onProgress }
    }

    final class Probe: UIView, UIGestureRecognizerDelegate {
        var onRoot: () -> Void = {}
        var onProgress: (CGFloat) -> Void = { _ in }
        private static let distance: CGFloat = 110
        private var pan: UIPanGestureRecognizer?
        private weak var host: UIViewController?
        private var p: CGFloat = 0
        private var quietUntil = Date.distantPast   // 返回后的惯性不能再退一级

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
            guard window != nil else { return }
            var r: UIResponder? = next, top: UIViewController?
            while let x = r { if let c = x as? UIViewController { top = c; if c.presentingViewController != nil, c.parent == nil { break } }; r = x.next }
            guard let top else { return }
            host = top
            let g = UIPanGestureRecognizer(target: self, action: #selector(swipe(_:)))
            g.allowedScrollTypesMask = .continuous
            g.allowedTouchTypes = []
            g.delegate = self
            top.view.addGestureRecognizer(g)
            pan = g
            #if DEBUG
            demo()
            #endif
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan, let g = pan, let v = g.view else { return true }
            guard Date() > quietUntil, host?.presentedViewController == nil else { return false }
            var d = g.velocity(in: v)
            if abs(d.x) < 1, abs(d.y) < 1 { d = g.translation(in: v) }
            guard d.x > 0, d.x > abs(d.y) * 1.5 else { return false }
            // 指着能横滑的列表、而且还没滑到头：先让它滑
            var hit = v.hitTest(g.location(in: v), with: nil)
            while let x = hit {
                if let s = x as? UIScrollView, s.contentSize.width > s.bounds.width + 1, s.contentOffset.x > -s.adjustedContentInset.left + 1 { return false }
                hit = x.superview
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }

        @objc private func swipe(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed: update(g.translation(in: g.view).x)
            case .ended: finish(go: p >= 1)
            default: finish(go: false)
            }
        }
        private func update(_ x: CGFloat) { p = max(0.001, x / Self.distance); onProgress(p) }
        private func finish(go: Bool) {
            p = 0; onProgress(0)
            guard go else { return }
            quietUntil = Date().addingTimeInterval(0.7)
            if let n = host.flatMap(Self.nav), n.viewControllers.count > 1 {
                HGTrace.log("mac 双指返回 退一级 \(n.viewControllers.count)")
                n.popViewController(animated: true)
            } else {
                HGTrace.log("mac 双指返回 关闭")
                onRoot()
            }
        }
        private static func nav(_ c: UIViewController) -> UINavigationController? {
            if let n = c as? UINavigationController { return n }
            for x in c.children { if let n = nav(x) { return n } }
            return nil
        }
        #if DEBUG
        /// 测试：到点按「没滑够、滑够、再滑够」走一遍。真触控板事件模拟不出来，只验证后半段逻辑
        private func demo() {
            guard let s = Double(ProcessInfo.processInfo.environment["HG_MAC_BACKSWIPE"] ?? "") else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(s))
                for far: CGFloat in [70, 130, 130] {
                    guard let self, self.window != nil else { return }
                    for i in 1...10 { self.update(far * CGFloat(i) / 10); try? await Task.sleep(for: .milliseconds(30)) }
                    HGTrace.log("backtest 滑到 \(Int(far))")
                    try? await Task.sleep(for: .seconds(2.5))
                    self.finish(go: self.p >= 1)
                    try? await Task.sleep(for: .seconds(2.5))
                }
            }
        }
        #endif
    }
}

/// 音量滑条：鼠标移到胶囊的音量格上弹出
struct HGMacVolumeBar: View {
    @State private var audio = HGMacAudio.shared
    var body: some View {
        let shown = audio.muted ? 0 : audio.volume
        HStack(spacing: 10) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25)).frame(height: 5)
                    Capsule().fill(HGShelfFont.gold).frame(width: max(5, g.size.width * shown), height: 5)
                    Circle().fill(.white).frame(width: 15, height: 15).offset(x: (g.size.width - 15) * shown)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { audio.set($0.location.x / max(g.size.width, 1)) })
            }
            .frame(width: 130)
            Text("\(Int((shown * 100).rounded()))").font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white).frame(width: 32, alignment: .trailing)
        }
        .padding(.horizontal, 16).frame(height: 44)
        .hgTintedGlass(Color.black.opacity(0.6), in: Capsule())
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("音量").accessibilityValue("\(Int((shown * 100).rounded()))%")
        .accessibilityAdjustableAction { audio.set(audio.volume + ($0 == .increment ? 0.1 : -0.1)) }
        .accessibilityIdentifier("hg.nav.volume.bar")
    }
}
#endif

import SwiftUI

extension View {
    /// 鼠标停在这块菜单上时，沉浸式先不藏；手机上原样返回
    @ViewBuilder func hgMacKeepsChrome() -> some View {
        #if targetEnvironment(macCatalyst)
        onHover { HGMacPointer.shared.onChrome = $0 }
        #else
        self
        #endif
    }
}
