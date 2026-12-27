#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Mac 窗口：可自由拉伸，最小 800×560
@MainActor enum HGMacWindow {
    static func configure() {
        for case let ws as UIWindowScene in UIApplication.shared.connectedScenes {
            ws.sizeRestrictions?.minimumSize = CGSize(width: 800, height: 560)
            ws.sizeRestrictions?.maximumSize = CGSize(width: 10_000, height: 10_000)
            // 标题栏透明，画面铺到顶，只留红黄绿三个点
            ws.titlebar?.titleVisibility = .hidden
            ws.titlebar?.toolbar = nil
        }
        clearTitlebar()
        #if DEBUG
        HGMacScrollTest.runIfAsked()
        #endif
        // 窗口刚出现时 AppKit 那边可能还没建好，稍后补一次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { clearTitlebar() }
    }
}

extension HGMacWindow {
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
        guard let s = Double(ProcessInfo.processInfo.environment["HG_MAC_SCROLL"] ?? "") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(s))
            await burst(-60)
            try? await Task.sleep(for: .seconds(5))
            await burst(60)
        }
    }
    private static func burst(_ dy: Int32) async {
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
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: last ? 0 : dy, wheel2: 0, wheel3: 0) else { continue }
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
    case toggle, back10, forward10, previous, next, close

    var title: String {
        switch self {
        case .toggle: "播放 / 暂停"
        case .back10: "后退 10 秒"
        case .forward10: "前进 10 秒"
        case .previous: "上一集"
        case .next: "下一集"
        case .close: "返回"
        }
    }
    var input: String {
        switch self {
        case .toggle: " "
        case .back10: UIKeyCommand.inputLeftArrow
        case .forward10: UIKeyCommand.inputRightArrow
        case .previous: UIKeyCommand.inputUpArrow
        case .next: UIKeyCommand.inputDownArrow
        case .close: UIKeyCommand.inputEscape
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
    static var enabled: Bool { !handlers.isEmpty && !typing }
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
        let items = HGMacKey.allCases.map { k in
            let c = UIKeyCommand(title: k.title, action: #selector(hgMacKey(_:)), input: k.input, modifierFlags: [], propertyList: k.rawValue)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        builder.insertSibling(UIMenu(title: "播放", identifier: .init("me.rrmm.hongguo.playback"), children: items), afterMenu: .view)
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
