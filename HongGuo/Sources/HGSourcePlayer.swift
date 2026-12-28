import AVKit
import UIKit

/// 直播台和 NAS 影片用系统全屏播放器：自带进度、画中画、隔空播放、字幕和音轨菜单。
/// 不走短剧播放页（那边是选集、弹幕、预加载下一集的一整套）。
@MainActor final class HGSourcePlayer: NSObject, AVPlayerViewControllerDelegate {
    static let shared = HGSourcePlayer()

    private var controller: AVPlayerViewController?
    private var statusWatch: NSKeyValueObservation?
    private var endWatch: NSObjectProtocol?
    private var ticker: Task<Void, Never>?
    private var play: HGJellyfinPlay?
    private var pip = false
    private var onFail: ((String) -> Void)?
    private var onClose: (() -> Void)?
    private var onReady: (() -> Void)?
    private var onTick: ((Double, Double) -> Void)?
    private var onEnd: (() -> Void)?

    func live(_ c: HGLiveChannel, onFail: @escaping (String) -> Void) {
        var options: [String: Any] = [:]
        if let ua = c.userAgent { options[AVURLAssetHTTPUserAgentKey] = ua }
        open(AVURLAsset(url: c.url, options: options), title: c.name, startAt: 0, play: nil, onFail: onFail, onClose: nil)
        onReady = { HGLiveStore.shared.dead.remove(c.url) }
    }

    /// 影视接口的片：进度记在本机，放完回调接下一集
    func vod(_ url: URL, title: String, startAt: Double, onTick: @escaping (Double, Double) -> Void, onEnd: @escaping () -> Void, onFail: @escaping (String) -> Void) {
        open(AVURLAsset(url: url), title: title, startAt: startAt, play: nil, onFail: onFail, onClose: nil)
        guard controller != nil else { return }
        self.onTick = onTick; self.onEnd = onEnd
    }

    func movie(_ item: HGJellyfinItem, onFail: @escaping (String) -> Void, onClose: @escaping () -> Void) async {
        do {
            let p = try await HGJellyfin.shared.play(item)
            // 看到 95% 以后算看完，从头放
            let start = item.position > 30 && (item.duration == 0 || item.position < item.duration * 0.95) ? item.position : 0
            open(AVURLAsset(url: p.url), title: item.title, startAt: start, play: p, onFail: { [weak self] reason in
                // 原文件放不了，或只换了封装但手机解不了画面编码：让 NAS 重转成 H.264 再试一次
                guard let self, p.direct || !reason.hasPrefix("连接超时") else { onFail(reason); return }
                Task {
                    do {
                        let q = try await HGJellyfin.shared.play(item, forceConvert: true)
                        self.open(AVURLAsset(url: q.url), title: item.title, startAt: start, play: q, onFail: onFail, onClose: onClose)
                    } catch { onFail(error.localizedDescription) }
                }
            }, onClose: onClose)
        } catch { onFail(error.localizedDescription) }
    }

    private func open(_ asset: AVURLAsset, title: String, startAt: Double, play p: HGJellyfinPlay?, onFail: @escaping (String) -> Void, onClose: (() -> Void)?) {
        finish(animated: false)
        guard let top = Self.topController() else { onFail("现在打不开播放器"); return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let item = AVPlayerItem(asset: asset)
        let meta = AVMutableMetadataItem()
        meta.identifier = .commonIdentifierTitle; meta.value = title as NSString; meta.extendedLanguageTag = "und"
        item.externalMetadata = [meta]
        let player = AVPlayer(playerItem: item)
        let vc = AVPlayerViewController()
        vc.player = player
        vc.delegate = self
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        controller = vc; play = p; self.onFail = onFail; self.onClose = onClose
        statusWatch = item.observe(\.status) { [weak self] i, _ in
            Task { @MainActor in
                guard let self, self.controller?.player?.currentItem === i else { return }
                if i.status == .failed { self.fail(i.error) }
                if i.status == .readyToPlay { self.onReady?() }
                #if DEBUG
                if i.status == .readyToPlay, let g = try? await i.asset.loadMediaSelectionGroup(for: .legible) { NSLog("HGSOURCE subtitles=%d", g.options.count) }
                #endif
            }
        }
        endWatch = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                let next = self?.onEnd
                self?.finish(animated: next == nil) { next?() }
            }
        }
        if startAt > 0 { player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .positiveInfinity) }
        top.present(vc, animated: true) { player.play() }
        if let p { HGJellyfin.shared.report(.start, p, seconds: startAt, paused: false) }
        ticker = Task { [weak self, weak vc] in
            var n = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let vc, self.controller === vc, !Task.isCancelled else { return }
                n += 1
                // 关掉播放器的回调偶尔不来：不在屏上也不在画中画，就当关了
                if n > 2, vc.presentingViewController == nil, !self.pip { self.finish(animated: false); return }
                if n == 25, item.status == .unknown { self.fail(nil); return }
                #if DEBUG
                if n % 3 == 0 { NSLog("HGSOURCE t=%.1f status=%d rate=%.1f size=%@ direct=%d", player.currentTime().seconds, item.status.rawValue, player.rate, NSCoder.string(for: item.presentationSize), p?.direct == true ? 1 : 0) }
                #endif
                if n % 5 == 0, item.status == .readyToPlay { self.onTick?(player.currentTime().seconds, item.duration.seconds) }
                if n % 10 == 0, let p, item.status == .readyToPlay {
                    HGJellyfin.shared.report(.progress, p, seconds: player.currentTime().seconds, paused: player.rate == 0)
                }
            }
        }
    }

    private func fail(_ error: Error?) {
        let handler = onFail
        #if DEBUG
        NSLog("HGSOURCE fail %@", String(describing: error))
        #endif
        let code = (error as NSError?)?.code
        let reason: String = error == nil ? "连接超时，这个地址现在没有响应"
            : code == NSURLErrorNotConnectedToInternet ? "手机没有联网"
            : "放不出来：\(error!.localizedDescription)"
        onClose = nil
        finish(animated: true) { handler?(reason) }
    }

    private func finish(animated: Bool, then: (() -> Void)? = nil) {
        guard let vc = controller else { then?(); return }
        ticker?.cancel(); ticker = nil
        statusWatch = nil
        if let e = endWatch { NotificationCenter.default.removeObserver(e); endWatch = nil }
        if let p = play, let player = vc.player, player.currentItem?.status == .readyToPlay {
            HGJellyfin.shared.report(.stop, p, seconds: player.currentTime().seconds, paused: true)
        }
        if let t = onTick, let i = vc.player?.currentItem, i.status == .readyToPlay { t(i.currentTime().seconds, i.duration.seconds) }
        vc.player?.pause(); vc.player = nil
        let closed = onClose
        controller = nil; play = nil; onFail = nil; onClose = nil; onReady = nil; onTick = nil; onEnd = nil; pip = false
        if vc.presentingViewController != nil { vc.dismiss(animated: animated) { closed?(); then?() } } else { closed?(); then?() }
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    // MARK: AVPlayerViewControllerDelegate

    func playerViewController(_ vc: AVPlayerViewController, willEndFullScreenPresentationWithAnimationCoordinator coordinator: UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] ctx in
            guard let self, !ctx.isCancelled, !self.pip, self.controller === vc else { return }
            self.finish(animated: false)
        }
    }
    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) { pip = true }
    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
        pip = false
        if controller === vc, vc.presentingViewController == nil { finish(animated: false) }
    }
    func playerViewController(_ vc: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        guard controller === vc, vc.presentingViewController == nil, let top = Self.topController() else { done(true); return }
        top.present(vc, animated: true) { done(true) }
    }
}
