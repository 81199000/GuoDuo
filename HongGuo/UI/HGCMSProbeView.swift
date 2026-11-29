#if DEBUG
import AVKit
import SwiftUI

struct HGCMSProbeView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var source = HGCMSProbe.sources[0]
    @State private var titles: [HGCMSProbe.Title] = []
    @State private var player = AVPlayer()
    @State private var report: [String] = []
    @State private var playing = false
    @State private var message = ""
    @State private var revision = 0
    @State private var selectedEpisode: HGCMSProbe.Episode?
    @State private var autoFinished = false
    let auto: Bool

    var body: some View {
        NavigationStack {
            List {
                if playing {
                    Section {
                        VideoPlayer(player: player)
                            .aspectRatio(16.0 / 9, contentMode: .fit)
                    }
                }
                if auto {
                    Section("自动点播验收") {
                        Text(autoFinished ? "自动测试已结束，可以手动点播" : "正在轮测片源，暂不可手动点播")
                        ForEach(report, id: \.self) { Text($0) }
                    }
                }
                Section {
                    Picker("片源", selection: Binding(get: { source.id }, set: { id in
                        if let match = HGCMSProbe.sources.first(where: { $0.id == id }) { source = match }
                    })) {
                        ForEach(HGCMSProbe.sources) { Text($0.name).tag($0.id) }
                    }
                    TextField("搜片名", text: $query)
                        .submitLabel(.search)
                        .onSubmit { revision += 1 }
                    Button("加载 / 搜索") { revision += 1 }
                    if let url = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_ts/master.m3u8") {
                        Button("播放 Apple 测试流") {
                            selectedEpisode = .init(id: "control", label: "Apple 测试流", url: url)
                        }.disabled(auto && !autoFinished)
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                }
                ForEach(titles) { title in
                    DisclosureGroup(title.name) {
                        if title.episodes.isEmpty { Text("没有直连 HLS / MP4") }
                        ForEach(title.episodes) { episode in
                            Button(episode.label) { selectedEpisode = episode }
                                .disabled(auto && !autoFinished)
                        }
                    }
                }
            }
            .navigationTitle("TVBox 片源测试")
            .toolbar { Button("关闭") { dismiss() } }
            .task(id: "\(source.id):\(revision)") { await loadCatalog() }
            .task { if auto { await runSmoke() } }
            .sheet(item: $selectedEpisode) { HGCMSEpisodePreview(episode: $0) }
            .onDisappear { stop() }
        }
    }

    private func loadCatalog() async {
        message = "加载中…"
        titles = []
        do {
            let result = try await HGCMSProbe.catalog(source, query: query.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !Task.isCancelled else { return }
            titles = result
            message = result.isEmpty ? "没有结果" : "\(result.count) 条结果"
        } catch {
            guard !Task.isCancelled else { return }
            message = "目录读取失败：\(error.localizedDescription)"
        }
    }

    private func start(_ episode: HGCMSProbe.Episode) {
        playing = true
        player.replaceCurrentItem(with: AVPlayerItem(url: episode.url))
        player.play()
    }

    private func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playing = false
    }

    private func runSmoke() async {
        func log(_ message: String) {
            report.append(message)
            HGTrace.log("CMS4451 \(message)")
        }
        player.isMuted = true
        defer { stop(); player.isMuted = false; autoFinished = true }
        log("BEGIN")
        for entry in HGCMSProbe.sources {
            guard !Task.isCancelled else { return }
            do {
                let result = try await HGCMSProbe.catalog(entry, query: "")
                let samples = result.prefix(8).compactMap { $0.episodes.first }.prefix(2)
                log("\(entry.id) catalog=\(result.count) candidates=\(samples.count)")
                var outcomes: [String] = []
                var success = false
                for episode in samples {
                    guard !Task.isCancelled else { return }
                    start(episode)
                    for _ in 0..<28 {
                        try await Task.sleep(for: .milliseconds(250))
                        guard let item = player.currentItem else { break }
                        if item.status == .failed { break }
                        let seconds = item.currentTime().seconds
                        if seconds >= 2, item.presentationSize.width > 0, item.presentationSize.height > 0 {
                            log("\(entry.id) PLAYING \(Int(seconds))s \(Int(item.presentationSize.width))x\(Int(item.presentationSize.height))")
                            success = true
                            break
                        }
                    }
                    if success { break }
                    if let e = player.currentItem?.error as NSError? {
                        outcomes.append("\(e.domain)/\(e.code)")
                    } else { outcomes.append("timeout") }
                }
                if !success { log("\(entry.id) NO_PLAY \(outcomes.joined(separator: ","))") }
                stop()
            } catch is CancellationError { return }
            catch { log("\(entry.id) CATALOG_FAIL \((error as NSError).domain)/\((error as NSError).code)") }
        }
        log("END")
    }
}

private struct HGCMSEpisodePreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()
    @State private var status = "正在连接片源…"
    let episode: HGCMSProbe.Episode

    var body: some View {
        NavigationStack {
            VStack {
                VideoPlayer(player: player).aspectRatio(16.0 / 9, contentMode: .fit)
                Text(status).accessibilityIdentifier("hg.cms.playbackStatus")
                Spacer()
            }
            .navigationTitle(episode.label)
            .toolbar { Button("关闭") { dismiss() } }
            .task { await play() }
            .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
        }
    }

    private func play() async {
        HGTrace.log("CMS4452 MANUAL_START")
        let item = AVPlayerItem(url: episode.url)
        player.replaceCurrentItem(with: item)
        player.play()
        for _ in 0..<40 {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            if item.status == .failed {
                let error = item.error as NSError?
                status = "播放失败：片源地址不可用（\(error?.code ?? 0)）"
                HGTrace.log("CMS4452 MANUAL_FAIL \(error?.domain ?? "unknown")/\(error?.code ?? 0)")
                return
            }
            if item.currentTime().seconds >= 1, item.presentationSize.width > 0 {
                status = "正在播放"
                HGTrace.log("CMS4452 MANUAL_PLAYING")
                return
            }
        }
        player.pause()
        status = "连接超时，请换一条片源"
        HGTrace.log("CMS4452 MANUAL_TIMEOUT")
    }
}
#endif
