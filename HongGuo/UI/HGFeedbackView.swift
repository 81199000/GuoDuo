import SwiftUI
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

// 问题反馈：描述 + 机型 / 系统（自动填好可改）+ 截图 / 视频（>10MB 自动压缩）+ 操作日志
// 现阶段只做前端交互，提交不发网络（演示），记录存在本机「我的反馈」里。

// MARK: - 设备信息（只读机型代号和系统版本，不碰任何个人信息）

enum HGDeviceInfo {
    static var identifier: String {
        #if targetEnvironment(simulator)
        if let s = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return s }
        #endif
        var u = utsname()
        uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    static var model: String { HGDeviceNames.table[identifier] ?? identifier }
    static var system: String { "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)" }
    static var appVersion: String { "GuoDuo \(HGUpdateChecker.currentVersion) (\(HGUpdateChecker.currentBuild))" }
}

// MARK: - 我的反馈（本机记录）

struct HGFeedbackRecord: Codable, Identifiable, Hashable {
    let id: String
    let date: Date
    let kind: String
    let text: String
    let device: String
    let system: String
    let version: String
    let images: Int
    let videoBytes: Int?
    let logAttached: Bool
    var status: Status
    var reply: String?

    enum Status: String, Codable, CaseIterable {
        case received = "已收到", working = "处理中", cannotReproduce = "暂时没能复现", fixed = "已修复", closed = "已关闭"
        var tint: Color {
            switch self {
            case .received: HGTheme.textSecondary
            case .working: .blue
            case .cannotReproduce: .orange
            case .fixed: .green
            case .closed: HGTheme.textTertiary
            }
        }
    }
}

@MainActor @Observable
final class HGFeedbackStore {
    static let shared = HGFeedbackStore()
    private static let key = "hg.feedback.mine.v1"
    private(set) var records: [HGFeedbackRecord] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.key),
           let r = try? JSONDecoder().decode([HGFeedbackRecord].self, from: d) { records = r }
    }
    func add(_ r: HGFeedbackRecord) {
        records.insert(r, at: 0)
        if let d = try? JSONEncoder().encode(records) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

// MARK: - 附件

struct HGPickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { r in
            let ext = r.file.pathExtension.isEmpty ? "mov" : r.file.pathExtension
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent("fb-src-\(UUID().uuidString.prefix(8)).\(ext)")
            try FileManager.default.copyItem(at: r.file, to: dst)
            return Self(url: dst)
        }
    }
}

@MainActor @Observable
final class HGFeedbackDraft {
    struct Shot: Identifiable { let id = UUID(); let image: UIImage }
    struct Video: Identifiable {
        var id = UUID()
        var url: URL?
        var thumb: UIImage?
        var duration: Double = 0
        var originalBytes = 0
        var bytes = 0
        var progress: Double?     // 压缩中 0…1
        var compressed = false
        var error: String?
        var loading: Bool { url == nil }
    }

    static let maxShots = 3
    var shots: [Shot] = []
    var video: Video?
    var notice: String?
    var busy: Bool { video?.loading == true || video?.progress != nil }
    var slotsLeft: Int { Self.maxShots - shots.count + (video == nil ? 1 : 0) }

    func ingest(_ items: [PhotosPickerItem]) async {
        notice = nil
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                if video != nil { notice = "只能附 1 段视频，多选的没加上"; continue }
                await addVideo(item)
            } else {
                if shots.count >= Self.maxShots { notice = "最多 \(Self.maxShots) 张截图，多选的没加上"; continue }
                if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) {
                    shots.append(Shot(image: img))
                }
            }
        }
    }

    func addVideo(file: URL) async {
        video = Video()
        await prepare(file)
    }

    private func addVideo(_ item: PhotosPickerItem) async {
        video = Video()
        guard let m = try? await item.loadTransferable(type: HGPickedMovie.self) else {
            video = nil; notice = "视频读取失败，换一段试试"; return
        }
        await prepare(m.url)
    }

    private func prepare(_ url: URL) async {
        guard let id = video?.id else { return }
        let asset = AVURLAsset(url: url)
        let bytes = Self.size(url)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 300, height: 300)
        let thumb = (try? await gen.image(at: CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)).image).map { UIImage(cgImage: $0) }
        guard video?.id == id else { return }
        video = Video(id: id, url: url, thumb: thumb, duration: duration, originalBytes: bytes, bytes: bytes,
                      progress: bytes > HGVideoCompressor.threshold ? 0 : nil)
        HGTrace.log("ui 反馈 选了视频 \(bytes / 1024)KB \(Int(duration))s")
        guard bytes > HGVideoCompressor.threshold else { return }
        do {
            let out = try await HGVideoCompressor.compress(url) { p in
                Task { @MainActor [weak self] in if self?.video?.id == id, self?.video?.progress != nil { self?.video?.progress = p } }
            }
            guard video?.id == id else { try? FileManager.default.removeItem(at: out); return }
            let nb = Self.size(out)
            if nb < bytes {
                video?.url = out; video?.bytes = nb; video?.compressed = true
            } else {
                try? FileManager.default.removeItem(at: out)
            }
            video?.progress = nil
            HGTrace.log("ui 反馈 视频压缩 \(bytes / 1024)KB → \(nb / 1024)KB")
        } catch {
            guard video?.id == id else { return }
            video?.progress = nil
            video?.error = "压缩没成功，会按原视频发送"
            HGTrace.log("ui 反馈 视频压缩失败 \(error.localizedDescription)")
        }
    }

    func removeVideo() { video = nil; notice = nil }
    func removeShot(_ s: Shot) { shots.removeAll { $0.id == s.id }; notice = nil }

    static func size(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.intValue ?? 0 }
}

private func hgBytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
private func hgDuration(_ s: Double) -> String { let t = Int(s.rounded()); return String(format: "%d:%02d", t / 60, t % 60) }

// MARK: - 反馈页

struct HGFeedbackScreen: View {
    enum Kind: String, CaseIterable { case bug = "Bug", suggestion = "建议", other = "其他" }

    @State private var kind: Kind = .bug
    @State private var text = ""
    @State private var device = HGDeviceInfo.model
    @State private var system = HGDeviceInfo.system
    @State private var draft = HGFeedbackDraft()
    @State private var picks: [PhotosPickerItem] = []
    @State private var attachLog = true
    @State private var logBytes: Int?
    @State private var sending = false
    @State private var done: HGFeedbackRecord?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { trimmed.count >= 4 && !draft.busy && !sending }

    var body: some View {
        Group {
            if let done { HGFeedbackDone(record: done) { dismiss() } } else { form }
        }
        .background(HGTheme.background)
        .navigationTitle("问题反馈")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            logBytes = HGTrace.fileSize
            HGTrace.log("ui 打开反馈页")
            #if DEBUG
            // 测试：直接带一段本机视频进来（模拟器里点不了系统相册）
            if let p = ProcessInfo.processInfo.environment["HG_FEEDBACK_VIDEO"], draft.video == nil {
                await draft.addVideo(file: URL(fileURLWithPath: p))
            }
            if let t = ProcessInfo.processInfo.environment["HG_FEEDBACK_TEXT"], text.isEmpty { text = t }
            #endif
        }
    }

    private var form: some View {
        List {
            Section {
                Picker("类型", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(kind == .bug ? "在哪个页面、做了什么、出现了什么问题？" : "说说你的想法")
                            .foregroundStyle(HGTheme.textTertiary)
                            .padding(.top, 8).padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .focused($focused)
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(HGTheme.textPrimary)
                        .accessibilityIdentifier("hg.feedback.text")
                        .onChange(of: text) { _, v in if v.count > 2000 { text = String(v.prefix(2000)) } }
                }
            } header: { Text("遇到了什么问题") } footer: {
                HStack {
                    if !trimmed.isEmpty && trimmed.count < 4 { Text("再多写几个字").foregroundStyle(HGTheme.accent) }
                    Spacer()
                    Text("\(text.count)/2000").monospacedDigit()
                }
            }
            .listRowBackground(HGTheme.surface)

            Section {
                attachmentGrid
                if let v = draft.video, !v.loading { videoStatus(v) }
                if let n = draft.notice { Text(n).font(.footnote).foregroundStyle(.orange) }
            } header: { Text("截图 / 视频") } footer: {
                Text("最多 \(HGFeedbackDraft.maxShots) 张截图和 1 段视频。超过 10MB 的视频会自动压缩。")
            }
            .listRowBackground(HGTheme.surface)

            Section {
                field("机型", "例如 iPhone 16 Pro", $device, id: "hg.feedback.device")
                field("系统", "例如 iOS 26.1", $system, id: "hg.feedback.system")
                HStack {
                    Text("版本").foregroundStyle(HGTheme.textSecondary).frame(width: 44, alignment: .leading)
                    Text(HGDeviceInfo.appVersion).foregroundStyle(HGTheme.textPrimary)
                    Spacer()
                }
            } header: { Text("设备") } footer: {
                Text("已自动填好，不对可以直接改。")
            }
            .listRowBackground(HGTheme.surface)

            Section {
                HGSettingRow(icon: "doc.text.magnifyingglass", tint: .indigo, title: "附带操作日志",
                             subtitle: logBytes.map { "最近的操作记录，约 \(hgBytes(min($0, 1_048_576)))" } ?? "暂时还没有日志") {
                    Toggle("附带操作日志", isOn: $attachLog).labelsHidden().tint(HGTheme.accent)
                }
                .accessibilityIdentifier("hg.feedback.log")
            } footer: {
                Text("记录 App 里的操作和播放出错情况，帮我们更快找到问题。不含账号密码。")
            }
            .listRowBackground(HGTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .disabled(sending)
        // 提交固定在底部：表单往下滚时导航栏会收起，放右上角会找不到
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !focused { submitBar }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focused = false }
            }
        }
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            picks = []
            Task { await draft.ingest(items) }
        }
    }

    private var submitBar: some View {
        VStack(spacing: 6) {
            Button { Task { await submit() } } label: {
                ZStack {
                    if sending { ProgressView().tint(HGTheme.textPrimary) } else { Text(submitTitle).font(.headline) }
                }
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(canSend ? HGTheme.accent : HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius + 2, style: .continuous))
                .foregroundStyle(canSend ? HGTheme.textPrimary : HGTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityIdentifier("hg.feedback.submit")
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(HGTheme.background)
    }

    private var submitTitle: String {
        if draft.busy { return "视频压缩中…" }
        if trimmed.count < 4 { return "先写一下遇到的问题" }
        return "提交"
    }

    private func field(_ label: String, _ prompt: String, _ value: Binding<String>, id: String) -> some View {
        HStack {
            Text(label).foregroundStyle(HGTheme.textSecondary).frame(width: 44, alignment: .leading)
            TextField(prompt, text: value)
                .foregroundStyle(HGTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(id)
        }
    }

    // MARK: 附件格子

    private let tile: CGFloat = 76

    private var attachmentGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tile, maximum: tile), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(draft.shots) { s in
                Color.clear
                    .overlay { Image(uiImage: s.image).resizable().scaledToFill() }
                    .frame(width: tile, height: tile)
                    .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                    .overlay(alignment: .topTrailing) { removeButton { draft.removeShot(s) } }
            }
            if let v = draft.video { videoTile(v) }
            if draft.slotsLeft > 0 {
                PhotosPicker(selection: $picks, maxSelectionCount: draft.slotsLeft,
                             matching: draft.video == nil ? .any(of: [.images, .videos]) : .images,
                             photoLibrary: .shared()) {
                    VStack(spacing: 4) {
                        Image(systemName: "plus").font(.title3.weight(.semibold))
                        Text("添加").font(.caption2)
                    }
                    .foregroundStyle(HGTheme.textSecondary)
                    .frame(width: tile, height: tile)
                    .background(HGTheme.surfaceHigh, in: RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hg.feedback.add")
            }
        }
        .padding(.vertical, 4)
    }

    private func videoTile(_ v: HGFeedbackDraft.Video) -> some View {
        ZStack {
            // 缩略图按格子裁：scaledToFill 直接放进 ZStack 会把 ZStack 撑大，底部的时长条就被裁出格子
            HGTheme.surfaceHigh
                .overlay { if let t = v.thumb { Image(uiImage: t).resizable().scaledToFill() } }
                .clipped()
            if v.loading {
                ProgressView()
            } else if let p = v.progress {
                Color.black.opacity(0.45)
                VStack(spacing: 4) {
                    ProgressView(value: p).progressViewStyle(.circular).tint(.white)
                    Text("\(Int(p * 100))%").font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                }
            } else {
                VStack {
                    Spacer()
                    HStack(spacing: 3) {
                        Image(systemName: "video.fill").font(.system(size: 9))
                        Text(hgDuration(v.duration)).font(.caption2.monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                }
            }
        }
        .frame(width: tile, height: tile)
        .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
        .overlay(alignment: .topTrailing) { removeButton { draft.removeVideo() } }
        .accessibilityIdentifier("hg.feedback.video")
    }

    @ViewBuilder
    private func videoStatus(_ v: HGFeedbackDraft.Video) -> some View {
        HStack(spacing: 6) {
            Image(systemName: v.progress != nil ? "arrow.down.right.and.arrow.up.left" : (v.error != nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                .foregroundStyle(v.error != nil ? .orange : (v.progress != nil ? HGTheme.textSecondary : .green))
            Group {
                if v.progress != nil {
                    Text("视频 \(hgBytes(v.originalBytes))，正在压缩…")
                } else if let e = v.error {
                    Text(e)
                } else if v.compressed {
                    Text("视频已压缩：\(hgBytes(v.originalBytes)) → \(hgBytes(v.bytes))")
                } else {
                    Text("视频 \(hgBytes(v.bytes))，不用压缩")
                }
            }
            .foregroundStyle(HGTheme.textSecondary)
            Spacer()
        }
        .font(.footnote)
        .accessibilityIdentifier("hg.feedback.videoStatus")
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.6))
                .font(.system(size: 20))
        }
        .buttonStyle(.plain)
        .padding(3)
    }

    // MARK: 提交（演示：不发网络）

    private func submit() async {
        focused = false
        sending = true
        try? await Task.sleep(for: .milliseconds(900))
        let f = DateFormatter(); f.dateFormat = "yyMMdd"
        let id = "F" + f.string(from: Date()) + String(format: "%04X", Int.random(in: 0...0xFFFF))
        let r = HGFeedbackRecord(id: id, date: Date(), kind: kind.rawValue, text: trimmed,
                                 device: device.trimmingCharacters(in: .whitespaces), system: system.trimmingCharacters(in: .whitespaces),
                                 version: HGDeviceInfo.appVersion, images: draft.shots.count,
                                 videoBytes: draft.video?.bytes, logAttached: attachLog && logBytes != nil,
                                 status: .received, reply: nil)
        HGFeedbackStore.shared.add(r)
        HGTrace.log("ui 反馈 提交（演示）\(id)")
        sending = false
        withAnimation(.snappy) { done = r }
    }
}

// MARK: - 提交成功

private struct HGFeedbackDone: View {
    let record: HGFeedbackRecord
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green)
            Text("已提交").font(.title2.weight(.semibold)).foregroundStyle(HGTheme.textPrimary)
            Text("编号 \(record.id)").font(.subheadline.monospaced()).foregroundStyle(HGTheme.textSecondary)
                .accessibilityIdentifier("hg.feedback.doneID")
            Text("处理进度会显示在「我的反馈」里。")
                .font(.subheadline).foregroundStyle(HGTheme.textSecondary)
            Text("演示版：这次没有真正发出去").font(.caption).foregroundStyle(.orange)
            Spacer()
            NavigationLink { HGMyFeedbackScreen() } label: {
                Text("查看我的反馈").font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                    .background(HGTheme.accent, in: RoundedRectangle(cornerRadius: HGTheme.radius + 2, style: .continuous))
                    .foregroundStyle(HGTheme.textPrimary)
            }
            .accessibilityIdentifier("hg.feedback.openMine")
            Button("完成", action: onClose).foregroundStyle(HGTheme.textSecondary).frame(height: 40)
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 我的反馈

struct HGMyFeedbackScreen: View {
    @State private var store = HGFeedbackStore.shared

    var body: some View {
        List {
            if store.records.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "tray").font(.title).foregroundStyle(HGTheme.textTertiary)
                        Text("还没有反馈过问题").foregroundStyle(HGTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 30)
                }
                .listRowBackground(HGTheme.surface)
            } else {
                Section {
                    ForEach(store.records) { r in
                        NavigationLink { HGFeedbackDetail(record: r) } label: { row(r) }
                    }
                } footer: { Text("开发者处理后，这里的状态会更新。") }
                .listRowBackground(HGTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.background)
        .navigationTitle("我的反馈")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ r: HGFeedbackRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                HGFeedbackStatusPill(status: r.status)
                Spacer()
                Text(r.date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN")))).font(.caption).foregroundStyle(HGTheme.textTertiary)
            }
            Text(r.text).lineLimit(2).foregroundStyle(HGTheme.textPrimary)
        }
        .padding(.vertical, 4)
    }
}

struct HGFeedbackStatusPill: View {
    let status: HGFeedbackRecord.Status
    var body: some View {
        Text(status.rawValue).font(.caption.weight(.semibold))
            .padding(.horizontal, 8).frame(height: 22)
            .foregroundStyle(status.tint)
            .background(status.tint.opacity(0.16), in: Capsule())
    }
}

private struct HGFeedbackDetail: View {
    let record: HGFeedbackRecord

    var body: some View {
        List {
            Section {
                HStack { HGFeedbackStatusPill(status: record.status); Spacer(); Text(record.id).font(.caption.monospaced()).foregroundStyle(HGTheme.textTertiary) }
                if let reply = record.reply {
                    Text(reply).foregroundStyle(HGTheme.textPrimary)
                } else {
                    Text("开发者还没有回复").foregroundStyle(HGTheme.textTertiary)
                }
            } header: { Text("处理进度") }
            .listRowBackground(HGTheme.surface)

            Section {
                Text(record.text).foregroundStyle(HGTheme.textPrimary).textSelection(.enabled)
            } header: { Text("你提交的问题（\(record.kind)）") }
            .listRowBackground(HGTheme.surface)

            Section {
                info("机型", record.device)
                info("系统", record.system)
                info("版本", record.version)
                info("附件", attachments)
                info("操作日志", record.logAttached ? "已附带" : "没有附带")
                info("提交时间", record.date.formatted(.dateTime.year().month().day().hour().minute().locale(Locale(identifier: "zh_CN"))))
            }
            .listRowBackground(HGTheme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(HGTheme.background)
        .navigationTitle("反馈详情")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var attachments: String {
        var p: [String] = []
        if record.images > 0 { p.append("截图 \(record.images) 张") }
        if let v = record.videoBytes { p.append("视频 \(hgBytes(v))") }
        return p.isEmpty ? "无" : p.joined(separator: "、")
    }

    private func info(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(HGTheme.textSecondary); Spacer(); Text(v).foregroundStyle(HGTheme.textPrimary).multilineTextAlignment(.trailing) }
    }
}
