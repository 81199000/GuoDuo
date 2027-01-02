import SwiftUI

#if targetEnvironment(macCatalyst)
/// 菜单栏命令和各页之间的小信箱
@MainActor @Observable final class HGMacNav {
    static let shared = HGMacNav()
    /// 加一 = 完整播放页自己退出
    var leave = 0
    /// 加一 = 搜索框拿到光标
    var focusSearch = 0
    /// 加一 = 推荐页换一批
    var refresh = 0
    /// 窗口大小：胶囊跟着它换尺寸（每次按新尺寸重画，不是拉伸）
    var window = CGSize(width: 1024, height: 768)

    func go(_ t: HGRootTab) {
        leave += 1
        HGRootRouter.shared.settings = false
        HGRootRouter.shared.go(t)
    }
}

/// 封面卡：鼠标移上去微微放大、提亮一圈边
private struct HGMacHover: ViewModifier {
    let radius: CGFloat
    @State private var hover = false
    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(.white.opacity(hover ? 0.35 : 0), lineWidth: 1.5).allowsHitTesting(false)
            }
            .scaleEffect(hover ? 1.03 : 1)
            .animation(.easeOut(duration: 0.15), value: hover)
            .onHover { hover = $0 }
    }
}
#endif

/// 右键菜单里的「播放 / 收藏 / 详情」；手机上是空的
struct HGMacCardItems: View {
    let series: HGSeries
    var favorite = true
    var body: some View {
        #if targetEnvironment(macCatalyst)
        Button("播放", systemImage: "play.fill") { Task { await play() } }
        if favorite {
            let on = HGLibrary.shared.isFavorite(series.id)
            Button(on ? "取消收藏" : "收藏", systemImage: on ? "star.slash" : "star") { HGLibrary.shared.toggleFavorite(series) }
        }
        Button("详情", systemImage: "info.circle") { HGRootRouter.shared.detail = series }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// 从上次看到的地方接着放；取不到集数就打开详情
    @MainActor private func play() async {
        guard let d = try? await HGAPI.detail(series.id), !d.episodes.isEmpty else { HGRootRouter.shared.detail = series; return }
        let p = HGLibrary.shared.progress(for: series.id)
        var s = series
        s.episode_count = d.episodes.count
        if (s.description ?? "").isEmpty { s.description = d.description }
        HGRootRouter.shared.player = HGPlayerRequest(series: s, episodes: d.episodes,
                                                     index: min(d.episodes.count - 1, p?.episodeIndex ?? 0), startAt: p?.position ?? 0)
    }
    #endif
}

extension View {
    /// Mac 鼠标悬停效果；手机上原样返回
    @ViewBuilder func hgMacHover(radius: CGFloat) -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(HGMacHover(radius: radius))
        #else
        self
        #endif
    }
    /// Mac 悬停 + 右键菜单；手机上原样返回
    @ViewBuilder func hgMacCard(_ s: HGSeries, radius: CGFloat) -> some View {
        #if targetEnvironment(macCatalyst)
        hgMacHover(radius: radius).contextMenu { HGMacCardItems(series: s) }
        #else
        self
        #endif
    }
}

/// 设置里手机和 Mac 说法不同的文案
enum HGMacText {
    #if targetEnvironment(macCatalyst)
    static let menuTitle = "菜单与操作"
    static let menuNote = "胶囊颜色和位置、快捷键、触控板手势"
    static let playbackNote = "清晰度、倍速、环境光、听书"
    static let bgNote = "窗口收起后继续播放声音"
    static let cardTitle = "控制中心播放卡片"
    static let cardNote = "关闭后控制中心不再显示正在播放，键盘和耳机的播放键也不控制播放"
    static let capsuleFooter = "菜单是一根竖胶囊，点图标切页；点「…」弹出更多。"
    static let largeTitle = false
    static let twoUp = "⌥ + 双指上滑"
    static let twoDown = "⌥ + 双指下滑"
    static let gestureHeader = "操作"
    static let gestureFooter = "双指上下滑或滚轮切集，双指左右滑快进快退，按住 2 倍速，双击点赞，双指捏拢让窗口贴合画面、张开恢复，右键出更多。按住 ⌥ 再双指滑：左滑选集，右滑返回，上滑、下滑按上面的设置。"
    static let brand = "原生 SwiftUI 的红果短剧客户端，Mac 版。开源免费，非官方。"
    #else
    static let menuTitle = "菜单与手势"
    static let menuNote = "胶囊颜色和位置、双指滑动、手势说明"
    static let playbackNote = "清晰度、倍速、环境光、听书、进度圈"
    static let fillTitle = "铺满全屏"
    static let fillNote = "竖版剧放大到屏幕宽度，关了是完整画面"
    static let bgNote = "退出 App 后继续播放声音"
    static let cardTitle = "锁屏播放卡片"
    static let cardNote = "关闭后灵动岛、锁屏、通知中心不再显示正在播放，耳机按键也不控制播放"
    static let capsuleFooter = "菜单是一根竖胶囊，按住上下滑有放大镜，松手就点；点「…」弹出更多。"
    static let largeTitle = true
    static let twoUp = "双指上滑"
    static let twoDown = "双指下滑"
    static let gestureHeader = "手势"
    static let gestureFooter = "上下滑切集，左右滑快进快退，长按 2 倍速，双击点赞，双指捏合切铺满，双指左滑详情、右滑返回。"
    static let brand = "原生 SwiftUI 的红果短剧客户端，适配 iPhone Duo 折叠屏、iPad 与普通 iPhone。开源免费，非官方。"
    #endif
}

#if targetEnvironment(macCatalyst)
/// 详情页接键盘：「返回」和「选集」都退回上一层
private struct HGMacBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID().uuidString
    func body(content: Content) -> some View {
        content
            .onAppear { HGMacKeys.push(id) { k in
                guard k == .close || k == .episodes else { return false }
                dismiss(); return true
            } }
            .onDisappear { HGMacKeys.pop(id) }
    }
}
#endif

extension View {
    /// 设置页：Mac 占满整个窗口，手机还是原来的弹窗
    @ViewBuilder func hgSettingsCover<V: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> V) -> some View {
        #if targetEnvironment(macCatalyst)
        fullScreenCover(isPresented: isPresented) { content().modifier(HGMacSwipeBack { isPresented.wrappedValue = false }) }
        #else
        sheet(isPresented: isPresented) { content().presentationDetents([.large]) }
        #endif
    }
    @ViewBuilder func hgMacBack() -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(HGMacBack())
        #else
        self
        #endif
    }
}
