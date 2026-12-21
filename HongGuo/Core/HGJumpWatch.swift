import AVFoundation

/// 排查用：播放位置突然往回跳 / 往前跳时记一笔（谁的播放器、跳了多少、当时状态）
@MainActor
enum HGJumpWatch {
    private static var tokens: [ObjectIdentifier: (AVPlayer, Any)] = [:]
    private static var last: [ObjectIdentifier: (t: Double, wall: CFTimeInterval)] = [:]

    static func watch(_ p: AVPlayer, _ tag: String) {
        let k = ObjectIdentifier(p)
        if let (old, tok) = tokens[k] { old.removeTimeObserver(tok) }
        last[k] = nil
        let tok = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak p] t in
            MainActor.assumeIsolated {
                guard let p else { return }
                let now = CACurrentMediaTime(), s = t.seconds
                guard s.isFinite else { return }
                if let l = last[k] {
                    let expect = l.t + (now - l.wall) * Double(p.rate)
                    if s < l.t - 0.25 || s > expect + 1.5 {
                        HGTrace.log("jump[\(tag)] \(String(format: "%.2f→%.2f", l.t, s)) rate=\(p.rate) status=\(p.timeControlStatus.rawValue)")
                    }
                }
                last[k] = (s, now)
            }
        }
        tokens[k] = (p, tok)
    }
}

/// 换画面层（盒面 ⇄ 播放页）后，播放器会退回上一个关键帧重解：盯 2 秒，落后就精确跳回该到的位置
@MainActor
enum HGRewindGuard {
    private static var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    static func arm(_ p: AVPlayer, from t: Double, at wall: CFTimeInterval = CACurrentMediaTime(), tag: String) {
        let k = ObjectIdentifier(p)
        tasks[k]?.cancel()
        guard t.isFinite, t > 0.3 else { tasks[k] = nil; return }
        tasks[k] = Task { @MainActor [weak p] in
            var fixes = 0
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(80))
                guard let p, !Task.isCancelled, fixes < 2 else { return }
                guard p.rate > 0 else { continue }
                let should = t + (CACurrentMediaTime() - wall) * Double(p.rate)
                let now = p.currentTime().seconds
                if now.isFinite, now < should - 0.25 {
                    fixes += 1
                    HGTrace.log("rewind[\(tag)] 纠正 \(String(format: "%.2f→%.2f", now, should))")
                    await p.seek(to: CMTime(seconds: should, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        }
    }

    static func disarm(_ p: AVPlayer) { tasks[ObjectIdentifier(p)]?.cancel(); tasks[ObjectIdentifier(p)] = nil }
}
