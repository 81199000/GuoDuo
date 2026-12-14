import SwiftUI
import UIKit

/// 沉浸式播放时，把播放进度画成一圈套在前摄外面：
/// 直板机套灵动岛（药丸），Duo 外屏套前摄挖孔（圆）。刘海屏、Duo 内屏（平时没有挖孔遮挡）不画。
enum HGCameraCutout {
    enum Kind { case pill, circle }
    struct Hole { let frame: CGRect; let kind: Kind }
    /// 设置「灵动岛进度圈」
    static let key = "hg.cameraRing.v1"

    /// 挖孔在 g 自己坐标系里的位置；没有就 nil
    @MainActor static func find(in g: GeometryProxy) -> Hole? {
        let bounds = CGRect(origin: .zero, size: g.size)
        if #available(iOS 27.1, *) {
            // Duo 外屏：系统给出前摄挖孔（小圆，约 37pt）；同时给的整条状态栏竖带太大，跳过
            for r in g.reservedRegions(kind: .occlusion) where r.isActive {
                let f = r.frame
                if f.width > 8, f.height > 8, f.width < 70, f.height < 70, f.intersects(bounds) {
                    return Hole(frame: f, kind: .circle)
                }
            }
        }
        if DYDuoMetrics.isDuoHardware { return nil }
        guard let island = islandInWindow() else { return nil }
        let origin = g.frame(in: .global).origin
        let f = island.offsetBy(dx: -origin.x, dy: -origin.y)
        return f.intersects(bounds) ? Hole(frame: f, kind: .pill) : nil
    }

    /// 灵动岛在窗口里的位置。系统公开接口在直板机上只报整条状态栏，
    /// 这里读屏幕描述里的排除区（竖屏坐标，读不到就不画），再转到当前界面方向。
    /// 刘海屏的排除区贴着屏幕顶边，不是浮着的药丸，不算。
    @MainActor static func islandInWindow() -> CGRect? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.keyWindow != nil }),
              let window = scene.keyWindow else { return nil }
        let screen = scene.screen
        guard screen.responds(to: NSSelectorFromString("_exclusionArea")),
              let shape = screen.value(forKey: "_exclusionArea") as AnyObject?,
              shape.responds(to: NSSelectorFromString("rect")),
              let rect = (shape.value(forKey: "rect") as? NSValue)?.cgRectValue else { return nil }
        guard rect.minY > 4, rect.width > rect.height * 2, rect.height > 20, rect.height < 50 else { return nil }
        return window.convert(rect, from: screen.fixedCoordinateSpace)
    }
}

/// 套在挖孔外面的进度圈：离挖孔 3pt，白色细线，从顶端正中顺时针走
struct HGCameraRing: View {
    let session: HGPlaybackSession
    static let gap: CGFloat = 3
    static let lineWidth: CGFloat = 2.5
    var body: some View {
        GeometryReader { g in
            if let hole = HGCameraCutout.find(in: g) {
                let pad = Self.gap + Self.lineWidth / 2
                let box = hole.frame.insetBy(dx: -pad, dy: -pad)
                HGCameraRingStroke(session: session, circle: hole.kind == .circle, lineWidth: Self.lineWidth)
                    .frame(width: box.width, height: box.height)
                    .position(x: box.midX, y: box.midY)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("hg.player.cameraRing")
    }
}

/// 只有这一小块读播放进度，每 0.25 秒只重画这一圈
private struct HGCameraRingStroke: View {
    let session: HGPlaybackSession
    let circle: Bool
    let lineWidth: CGFloat
    var body: some View {
        let frac = session.duration > 0 ? min(1, max(0, session.position / session.duration)) : 0
        ZStack {
            HGCutoutPath(circle: circle).stroke(.white.opacity(0.18), lineWidth: lineWidth)
            HGCutoutPath(circle: circle).trim(from: 0, to: max(frac, 0.004))
                .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .animation(.linear(duration: 0.25), value: frac)
        }
        .shadow(color: .black.opacity(0.45), radius: 1.5)
        .accessibilityValue("\(Int(frac * 100))%")
    }
}

/// 药丸 / 圆，起点在顶端正中、顺时针一圈（横屏时灵动岛是竖着的药丸）
struct HGCutoutPath: Shape {
    let circle: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if circle {
            p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: min(r.width, r.height) / 2,
                     startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false)
            return p
        }
        let rad = min(r.width, r.height) / 2
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        if r.width >= r.height {
            p.addLine(to: CGPoint(x: r.maxX - rad, y: r.minY))
            p.addArc(center: CGPoint(x: r.maxX - rad, y: r.midY), radius: rad, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: r.minX + rad, y: r.maxY))
            p.addArc(center: CGPoint(x: r.minX + rad, y: r.midY), radius: rad, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        } else {
            p.addArc(center: CGPoint(x: r.midX, y: r.minY + rad), radius: rad, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rad))
            p.addArc(center: CGPoint(x: r.midX, y: r.maxY - rad), radius: rad, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + rad))
            p.addArc(center: CGPoint(x: r.midX, y: r.minY + rad), radius: rad, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        p.closeSubpath()
        return p
    }
}
