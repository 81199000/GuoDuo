#if DEBUG && HUANGDOU_TEST
import AVKit
import SwiftUI

struct HGHuangdouView: View {
    typealias Contract = HGHuangdouContract
    @Environment(\.dismiss) private var dismiss
    @State private var titles: [Contract.Title] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error) }
                if !loaded { ProgressView("读取黄豆榜单") }
                if loaded && titles.isEmpty && error == nil { Text("暂无条目") }
                ForEach(titles) { title in
                    NavigationLink(title.name) { HGHuangdouEpisodesView(title: title) }
                }
            }
            .navigationTitle("黄豆")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("刷新") { revision += 1 } }
            }
            .task(id: revision) {
                loaded = false
                error = nil
                do {
                    let result = try await HGHuangdouCore.shared.ranking()
                    guard !Task.isCancelled else { return }
                    titles = result
                    HGTrace.log("HUANGDOU ranking rows=\(titles.count)")
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                    HGTrace.log("HUANGDOU ranking failed")
                }
                loaded = true
            }
        }
    }
}

private struct HGHuangdouEpisodesView: View {
    typealias Contract = HGHuangdouContract
    let title: Contract.Title
    @State private var detail: Contract.Detail?
    @State private var error: String?
    @State private var selected: Contract.Episode?

    var body: some View {
        List {
            if let error { Text(error) }
            else if detail == nil { ProgressView("读取分集") }
            else if detail?.episodes.isEmpty == true { Text("暂无分集") }
            ForEach(detail?.episodes ?? []) { episode in
                Button(episode.locked ? "第 \(episode.number) 集 · 会员" : "第 \(episode.number) 集") {
                    selected = episode
                }.disabled(episode.locked)
            }
        }
        .navigationTitle(title.name)
        .task {
            do {
                let result = try await HGHuangdouCore.shared.detail(title)
                guard !Task.isCancelled else { return }
                detail = result
                HGTrace.log("HUANGDOU detail episodes=\(result.episodes.count)")
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        .sheet(item: $selected) { episode in
            if let detail { HGHuangdouPlaybackView(episode: episode, detail: detail) }
        }
    }
}

private struct HGHuangdouPlaybackView: View {
    let episode: HGHuangdouContract.Episode
    let detail: HGHuangdouContract.Detail
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()
    @State private var status: String? = "正在解析播放地址…"
    @State private var session: String?

    var body: some View {
        NavigationStack {
            VideoPlayer(player: player)
                .overlay(alignment: .top) { if let status { Text(status).padding().background(.regularMaterial) } }
                .navigationTitle("第 \(episode.number) 集")
                .toolbar { Button("关闭") { dismiss() } }
        }
        .task {
            do {
                let plan = try await HGHuangdouCore.shared.resolve(episode, detail: detail)
                guard !Task.isCancelled else { HGHuangdouCore.shared.release(plan.session); return }
                session = plan.session
                let item = AVPlayerItem(url: plan.url)
                player.replaceCurrentItem(with: item)
                status = "连接中…"
                player.play()
                for _ in 0..<60 {
                    try await Task.sleep(for: .milliseconds(300))
                    if item.status == .failed { throw HGHuangdouContract.failure("播放器未能加载本集") }
                    if item.currentTime().seconds > 0.3 && item.presentationSize.width > 0 {
                        status = nil
                        HGTrace.log("HUANGDOU PLAYING episode=\(episode.number)")
                        return
                    }
                }
                throw HGHuangdouContract.failure("起播超时，请重试")
            } catch is CancellationError {} catch {
                status = error.localizedDescription
                stop()
                HGTrace.log("HUANGDOU PLAYBACK_FAILED episode=\(episode.number)")
            }
        }
        .onDisappear(perform: stop)
    }

    private func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let session { HGHuangdouCore.shared.release(session); self.session = nil }
    }
}
#endif
