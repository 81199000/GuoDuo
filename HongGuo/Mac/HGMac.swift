#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Mac 窗口：可自由拉伸；竖版剧要窄窗口，最小宽度见 HGMacFit.minWidth
@MainActor enum HGMacWindow {
    static func configure() {
        for case let ws as UIWindowScene in UIApplication.shared.connectedScenes {
            ws.sizeRestrictions?.minimumSize = CGSize(width: HGMacFit.minWidth, height: 560)
            ws.sizeRestrictions?.maximumSize = CGSize(width: 10_000, height: 10_000)
            // 标题栏透明，画面铺到顶，只留红黄绿三个点
            ws.titlebar?.titleVisibility = .hidden
            ws.titlebar?.toolbar = nil
        }
        if let w = scene?.keyWindow ?? scene?.windows.first { HGMacPointer.shared.attach(to: w) }
        clearTitlebar()
        #if DEBUG
        HGMacScrollTest.runIfAsked()
        #endif
        // 窗口刚出现时 AppKit 那边可能还没建好，稍后补一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { clearTitlebar() }
    }
}

extension HGMacWindow {
    static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.session.role == .windowApplication }
    }
    /// 窗口所在那块屏（只用横向，不分坐标系上下）
    static var screenFrame: CGRect? {
        ((nsWindow?.value(forKey: "screen") as? NSObject)?.value(forKey: "visibleFrame") as? NSValue)?.cgRectValue
    }
    private static var nsWindow: NSObject? {
        guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = cls.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return nil }
        return windows.first { "\(type(of: $0))" == "UINSWindow" }
    }
    static var isFullScreen: Bool { ((nsWindow?.value(forKey: "styleMask") as? UInt) ?? 0) & (1 << 14) != 0 }
    static func toggleFullScreen() { _ = nsWindow?.perform(NSSelectorFromString("toggleFullScreen:"), with: nil) }

    /// Catalyst 没开放标题栏底色，走 AppKit 窗口的 titlebarAppearsTransparent
    private static func clearTitlebar() {
        guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = cls.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return }
        for w in windows where w.responds(to: NSSelectorFromString("setTitlebarAppearsTransparent:")) {
            w.setValue(true, forKey: "titlebarAppearsTransparent")
            if w.responds(to: NSSelectorFromString("setTitlebarSeparatorStyle:")) { w.setValue(1, forKey: "titlebarSeparatorStyle") }
        }
    }
}

#if DEBUG
/// 自动化：HG_MAC_SCROLL=秒数，到点在程序内部派发一串触控板滚动（先下后上），不碰用户的鼠标
@MainActor enum HGMacScrollTest {
    static func runIfAsked() {
        if let s = Double(ProcessInfo.processInfo.environment["HG_MAC_PINCH"] ?? "") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                for spread in [false, false, true] {
                    HGTrace.log("pinchtest \(HGMacFit.pinch(spread: spread, 0.5625))")
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
        if let s = Double(ProcessInfo.processInfo.environment["HG_MAC_POINTER"] ?? "") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                for i in 0..<4 { HGMacPointer.shared.move(to: CGPoint(x: 200 + i * 20, y: 300)); try? await Task.sleep(for: .milliseconds(200)) }
                HGTrace.log("pointertest 动完")
            }
        }
        guard let s = Double(ProcessInfo.processInfo.environment["HG_MAC_SCROLL"] ?? "") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(s))
            await burst(-60)
            try? await Task.sleep(for: .seconds(5))
            await burst(60)
            try? await Task.sleep(for: .seconds(4))
            await burst(0, dx: 30)
        }
    }
    private static func burst(_ dy: Int32, dx: Int32 = 0) async {
        guard let appCls = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appCls.value(forKey: "sharedApplication") as? NSObject,
              let win = (app.value(forKey: "windows") as? [NSObject])?.first(where: { "\(type(of: $0))" == "UINSWindow" }),
              let num = win.value(forKey: "windowNumber") as? Int,
              let frame = (win.value(forKey: "frame") as? NSValue)?.cgRectValue,
              let evCls = NSClassFromString("NSEvent") as? NSObject.Type else { HGTrace.log("scrolltest 找不到窗口"); return }
        let screenH = CGDisplayBounds(CGMainDisplayID()).height
        HGTrace.log("scrolltest 开始 dy=\(dy) win=\(num) frame=\(frame)")
        for i in 0..<14 {
            let last = i == 13
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: last ? 0 : dy, wheel2: last ? 0 : dx, wheel3: 0) else { continue }
            e.location = CGPoint(x: frame.midX, y: screenH - frame.midY)
            for f: UInt32 in [91, 92] { if let k = CGEventField(rawValue: f) { e.setIntegerValueField(k, value: Int64(num)) } }
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : (last ? 4 : 2))
            let sel = NSSelectorFromString("eventWithCGEvent:")
            guard let ns = evCls.perform(sel, with: e)?.takeUnretainedValue() else { HGTrace.log("scrolltest 造不出事件"); return }
            _ = win.perform(NSSelectorFromString("sendEvent:"), with: ns)
            try? await Task.sleep(for: .milliseconds(16))
        }
        HGTrace.log("scrolltest 发完")
    }
}
#endif

/// 键盘 / 菜单栏「播放」菜单的一个动作
enum HGMacKey: String, CaseIterable {
    case toggle, back10, forward10, previous, next, fullscreen, fitWindow, immersive, mute, volumeUp, volumeDown, like, comments, episodes, danmaku, more, close

    private var spec: (title: String, input: String) {
        switch self {
        case .toggle: ("播放 / 暂停", " ")
        case .back10: ("后退 10 秒", UIKeyCommand.inputLeftArrow)
        case .forward10: ("前进 10 秒", UIKeyCommand.inputRightArrow)
        case .previous: ("上一集", UIKeyCommand.inputUpArrow)
        case .next: ("下一集", UIKeyCommand.inputDownArrow)
        case .fullscreen: ("全屏", "f")
        case .fitWindow: ("窗口贴合画面", "w")
        case .immersive: ("沉浸模式", "i")
        case .mute: ("静音", "m")
        case .volumeUp: ("音量加", "=")
        case .volumeDown: ("音量减", "-")
        case .like: ("点赞", "l")
        case .comments: ("评论", "c")
        case .episodes: ("选集", "e")
        case .danmaku: ("弹幕开关", "d")
        case .more: ("更多", "o")
        case .close: ("返回", UIKeyCommand.inputEscape)
        }
    }
    var title: String { spec.title }
    var defaultInput: String { spec.input }
    /// 现在用的键（设置 → 快捷键里可以改）
    var input: String { Self.custom[rawValue] ?? spec.input }

    private static let storeKey = "hg.mac.keys"
    private static var custom: [String: String] { UserDefaults.standard.dictionary(forKey: storeKey) as? [String: String] ?? [:] }
    /// 这个键已经给了别的动作就互换，两边都不会丢。返回被换的那个
    @discardableResult @MainActor static func assign(_ input: String, to k: HGMacKey) -> HGMacKey? {
        let old = k.input
        guard old != input else { return nil }
        var c = custom
        let other = allCases.first { $0 != k && $0.input == input }
        if let other { c[other.rawValue] = old }
        c[k.rawValue] = input
        UserDefaults.standard.set(c, forKey: storeKey)
        UIMenuSystem.main.setNeedsRebuild()
        return other
    }
    @MainActor static func resetAll() {
        UserDefaults.standard.removeObject(forKey: storeKey)
        UIMenuSystem.main.setNeedsRebuild()
    }
    static func label(_ input: String) -> String {
        switch input {
        case " ": "空格"
        case UIKeyCommand.inputLeftArrow: "←"
        case UIKeyCommand.inputRightArrow: "→"
        case UIKeyCommand.inputUpArrow: "↑"
        case UIKeyCommand.inputDownArrow: "↓"
        case UIKeyCommand.inputEscape: "Esc"
        default: input.uppercased()
        }
    }
    var label: String { Self.label(input) }
}

/// 录一个键：出现就抢键盘焦点，按下即回传；nil = 取消
struct HGMacKeyRecorder: UIViewRepresentable {
    let allowsEscape: Bool
    let onKey: (String?) -> Void
    func makeUIView(context: Context) -> Catcher { Catcher() }
    func updateUIView(_ v: Catcher, context: Context) { v.onKey = onKey; v.allowsEscape = allowsEscape }

    final class Catcher: UIView {
        var onKey: (String?) -> Void = { _ in }
        var allowsEscape = false
        override var canBecomeFirstResponder: Bool { true }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in _ = self?.becomeFirstResponder() }
        }
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let key = presses.first?.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]) else {
                super.pressesBegan(presses, with: event); return
            }
            switch key.keyCode {
            case .keyboardEscape: onKey(allowsEscape ? UIKeyCommand.inputEscape : nil)
            case .keyboardLeftArrow: onKey(UIKeyCommand.inputLeftArrow)
            case .keyboardRightArrow: onKey(UIKeyCommand.inputRightArrow)
            case .keyboardUpArrow: onKey(UIKeyCommand.inputUpArrow)
            case .keyboardDownArrow: onKey(UIKeyCommand.inputDownArrow)
            case .keyboardSpacebar: onKey(" ")
            default:
                let c = key.charactersIgnoringModifiers.lowercased()
                // 只收看得见的单个字符；Tab、回车、F1 这些不收
                guard c.count == 1, let u = c.unicodeScalars.first, u.value > 32, u.value < 127 else { return }
                onKey(c)
            }
        }
    }
}

/// 谁在最前面谁接键盘：播放页出现时压进来，离开时拿掉
@MainActor enum HGMacKeys {
    private static var handlers: [(id: String, run: (HGMacKey) -> Bool)] = []
    static func push(_ id: String, _ run: @escaping (HGMacKey) -> Bool) {
        handlers.removeAll { $0.id == id }
        handlers.append((id, run))
    }
    static func pop(_ id: String) { handlers.removeAll { $0.id == id } }
    static func send(_ k: HGMacKey) { _ = handlers.last?.run(k) }
    /// 正在打字时空格、方向键要留给输入框
    static var enabled: Bool { !handlers.isEmpty && !recording && !HGRootRouter.shared.settings && !typing }
    /// 正在设置里录键：菜单先不占任何键，按下去才录得到
    static var recording = false { didSet { if recording != oldValue { UIMenuSystem.main.setNeedsRebuild() } } }
    private static var typing: Bool {
        for case let ws as UIWindowScene in UIApplication.shared.connectedScenes {
            if let w = ws.keyWindow, let r = first(w), r is UITextInput { return true }
        }
        return false
    }
    private static func first(_ v: UIView) -> UIView? {
        if v.isFirstResponder { return v }
        for s in v.subviews { if let r = first(s) { return r } }
        return nil
    }
}

extension HGAppDelegate {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let items: [UIMenuElement] = HGMacKey.allCases.map { k in
            guard !HGMacKeys.recording else { return UICommand(title: k.title, action: #selector(hgMacKey(_:)), propertyList: k.rawValue) }
            let c = UIKeyCommand(title: k.title, action: #selector(hgMacKey(_:)), input: k.input, modifierFlags: [], propertyList: k.rawValue)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        builder.insertSibling(UIMenu(title: "播放", identifier: .init("me.rrmm.hongguo.playback"), children: items), afterMenu: .view)
        func nav(_ title: String, _ input: String, _ id: String) -> UIKeyCommand {
            let c = UIKeyCommand(title: title, action: #selector(hgMacNav(_:)), input: input, modifierFlags: .command, propertyList: id)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        builder.remove(menu: .find)   // 系统「查找」也占 ⌘F
        let go = [nav("首页", "1", "discover"), nav("推荐", "2", "feed"), nav("搜索", "3", "search"), nav("我的", "4", "mine"),
                  nav("搜索短剧", "f", "find"), nav("推荐换一批", "r", "refresh")]
        builder.insertSibling(UIMenu(title: "前往", identifier: .init("me.rrmm.hongguo.go"), children: go), beforeMenu: .window)
        builder.insertSibling(UIMenu(title: "", identifier: .init("me.rrmm.hongguo.settings"), options: .displayInline,
                                     children: [nav("设置…", ",", "settings")]), afterMenu: .about)
    }
    @objc func hgMacNav(_ c: UICommand) {
        switch c.propertyList as? String {
        case "settings": HGRootRouter.shared.settings = true
        case "find": HGMacNav.shared.go(.search); HGMacNav.shared.focusSearch += 1
        case "refresh": HGMacNav.shared.refresh += 1
        case let id?: if let t = HGRootTab.allCases.first(where: { "\($0)" == id }) { HGMacNav.shared.go(t) }
        case nil: break
        }
    }
    @objc func hgMacKey(_ c: UICommand) {
        guard let raw = c.propertyList as? String, let k = HGMacKey(rawValue: raw) else { return }
        HGMacKeys.send(k)
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(hgMacKey(_:)) { return HGMacKeys.enabled }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// 触控板两指滑动 / 鼠标滚轮 → 手机上的拖动（音多 Mac 版同款）。停手 idle 秒后算松手
struct HGMacScroll: UIViewRepresentable {
    var onChange: (CGSize) -> Void
    var onEnd: (CGSize) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = PassView()
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.allowedScrollTypesMask = [.continuous, .discrete]
        pan.allowedTouchTypes = []
        pan.cancelsTouchesInView = false
        v.addGestureRecognizer(pan)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class PassView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard bounds.contains(point) else { return nil }
            return event?.type == .touches ? nil : self
        }
    }
    final class Coordinator: NSObject {
        var parent: HGMacScroll
        private var total = CGSize.zero
        private var active = false
        private var timer: Timer?
        init(_ p: HGMacScroll) { parent = p }
        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began: total = .zero; active = true
            case .changed:
                let t = g.translation(in: g.view)
                total = CGSize(width: t.x, height: t.y)
                parent.onChange(total); arm()
            case .ended, .cancelled: arm()
            default: break
            }
        }
        private func arm() {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
                guard let self, self.active else { return }
                self.active = false
                self.parent.onEnd(self.total)
            }
        }
    }
}
#endif

import SwiftUI

extension View {
    /// Mac 新系统会在滚动画面顶部（标题栏下面）垫一层灰底，视频页不要；iPhone / iPad 不变
    @ViewBuilder func hgMacNoTopEdgeEffect() -> some View {
        #if targetEnvironment(macCatalyst)
        if #available(macCatalyst 26.0, *) { scrollEdgeEffectHidden(true, for: .all) } else { self }
        #else
        self
        #endif
    }
}
