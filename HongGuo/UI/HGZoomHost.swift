import AVFoundation
import CoreImage
import SwiftUI

/// 专辑架 → 播放页的放大状态
struct HGZoom {
    /// 盒子在屏幕上的位置（放大起点 / 缩回终点）
    var from: CGRect
    /// 盒面 / 播放页共用的那台播放器（盒面没在放时为空，只放大封面）
    var player: AVPlayer?
    /// 当前这一帧：新画面层出第一帧前垫在底下，不露封面、不闪
    var frame: UIImage?
    var cover: URL?
    var expanded = false
    /// 放大的画面还盖在播放页上面（播放页自己的画面出来就撤掉）
    var cardShown = true
    var readyAfter: Date
    /// 退出：整页往下收走（跟原来弹出页关掉一样）
    var closing = false
    var dropped = false

    private static let ci = CIContext(options: [.cacheIntermediates: false])
    static func grab(_ p: AVPlayer?, _ out: AVPlayerItemVideoOutput?) -> UIImage? {
        guard let p, let out else { return nil }
        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
                ?? out.copyPixelBuffer(forItemTime: p.currentTime(), itemTimeForDisplay: nil) else { return nil }
        let img = CIImage(cvPixelBuffer: pb)
        guard let cg = ci.createCGImage(img, from: img.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 专辑架点进来的播放页：盒面那块正在放的画面直接放大铺满，播放页在它底下接上；关掉时同一块画面缩回盒子
struct HGZoomHost: View {
    @State private var router = HGRootRouter.shared

    var body: some View {
        GeometryReader { geo in
            if let z = router.zoom {
                let full = CGRect(origin: .zero, size: geo.size)
                let r = z.expanded ? full : z.from
                ZStack(alignment: .topLeading) {
                    if let req = router.player {
                        HGPlayerScreen(request: req)
                            .environment(\.hgClosePlayer, { router.closeZoom() })
                            .frame(width: geo.size.width, height: geo.size.height)
                            .task(id: req.id) { await revealWhenReady(req) }
                    }
                    // 一直挂着（看不见时透明）：它的画面层早就出过帧，缩回时直接就是活的画面，不用等首帧
                    card(z)
                        .frame(width: max(r.width, 1), height: max(r.height, 1))
                        .clipShape(RoundedRectangle(cornerRadius: z.expanded ? 0 : 3, style: .continuous))
                        .rotation3DEffect(.degrees(z.expanded ? 0 : -12), axis: (0, 1, 0), perspective: 0.5)
                        .position(x: r.midX, y: r.midY)
                        .opacity(z.cardShown ? 1 : 0)
                        .allowsHitTesting(z.cardShown && router.player == nil)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .offset(y: z.dropped ? geo.size.height + 40 : 0)
                .allowsHitTesting(!z.closing)
            }
        }
        .ignoresSafeArea()
    }

    private func card(_ z: HGZoom) -> some View {
        ZStack {
            Color.black
            if let f = z.frame {
                Image(uiImage: f).resizable().scaledToFill()
            } else if let c = z.cover {
                HGCachedImage(url: c) { Color.black }
            }
            if let p = z.player { HGShelfVideo(player: p, fade: false) }
        }
        .clipped()
    }

    /// 播放页自己的画面层出了第一帧、放大也做完了：撤掉上面那块（同一台播放器、同一帧，看不出换层）
    private func revealWhenReady(_ req: HGPlayerRequest) async {
        let s = HGPlaybackSession.session(for: req)
        for _ in 0..<60 {
            if Task.isCancelled { return }
            if let z = router.zoom, s.displayReady, Date() >= z.readyAfter { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard router.player?.id == req.id else { return }
        withAnimation(.easeOut(duration: 0.12)) { router.zoom?.cardShown = false }
    }
}
