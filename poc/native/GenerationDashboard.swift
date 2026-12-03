import AppKit
import AVFoundation
import ImageIO
import SwiftUI

@MainActor struct GenerationDashboard: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let accent: Color
    @State private var calls: [Object] = []
    @State private var opened: Set<String> = []
    @State private var openedInitialChannel = false
    @State private var playingFile: URL?
    @State private var loading = false
    @State private var error = ""
    @State private var refreshingTask: String?
    private let timer = Timer.publish(every:2,on:.main,in:.common).autoconnect()

    private struct Channel: Identifiable {
        let id: String
        let name: String
        let calls: [Object]
        var inProgress: Int { calls.filter { ["queued","sending","submitted","running"].contains($0["state"] as? String ?? "") }.count }
    }

    private struct Receipt: Identifiable {
        let id: String
        let call: Object
        init?(_ call: Object) {
            guard let id = call["receiptID"] as? String else { return nil }
            self.id = id
            self.call = call
        }
    }

    private var channels: [Channel] {
        Dictionary(grouping:calls) { $0["uri"] as? String ?? "" }.compactMap { uri, rows in
            guard !uri.isEmpty else { return nil }
            let resource = model.catalog.first { $0["uri"] as? String == uri }
            let name = (resource?["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ??
                String(uri.dropFirst("keyport://api/".count))
            return Channel(id:uri,name:name,calls:rows)
        }.sorted {
            if ($0.inProgress > 0) != ($1.inProgress > 0) { return $0.inProgress > 0 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !error.isEmpty { Label(error,systemImage:"exclamationmark.circle").font(.callout) }
            if channels.isEmpty {
                Text(loading ? "正在读取调用状态…" : "暂无调用和产物")
                    .font(.headline).padding(.vertical,12)
            }
            ForEach(channels) { channel in
                VStack(spacing:0) {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.17)) {
                            if !opened.insert(channel.id).inserted { opened.remove(channel.id) }
                        }
                    } label: {
                        HStack(spacing:12) {
                            Image(systemName:opened.contains(channel.id) ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(width:14)
                            VStack(alignment:.leading,spacing:4) {
                                Text(channel.name).font(.headline)
                                Text(channel.id).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if channel.inProgress > 0 {
                                Text("\(channel.inProgress) 项进行中").font(.callout).foregroundStyle(accent)
                            }
                            Text("\(channel.calls.count) 条近期调用").font(.caption).foregroundStyle(.secondary)
                        }.padding(14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if opened.contains(channel.id) {
                        LazyVStack(spacing:0) {
                            ForEach(channel.calls.compactMap(Receipt.init)) { receipt in
                                Divider()
                                callRow(receipt.call)
                            }
                        }
                    }
                }.background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:12))
                    .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.primary.opacity(0.09)))
            }
        }
        .onAppear(perform:refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private func callRow(_ call: Object) -> some View {
        let assets = GenerationAsset.from(call)
        return HStack(alignment:.top,spacing:18) {
            callDetails(call).frame(maxWidth:.infinity,alignment:.leading)
            if !assets.isEmpty {
                VStack(alignment:.trailing,spacing:10) {
                    ForEach(assets) { asset in
                        GenerationAssetView(asset:asset,playingFile:$playingFile)
                    }
                }.frame(width:208)
            }
        }.padding(.horizontal,14).padding(.vertical,11)
    }

    private func callDetails(_ call: Object) -> some View {
        let state = call["state"] as? String ?? ""
        return VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(operationTitle(call["operation"] as? String ?? "")).font(.callout.weight(.medium))
                Text(call["client"] as? String ?? "本机调用").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if ["sending","running"].contains(state), call["progressPercent"] == nil { ProgressView().controlSize(.small) }
                Text(label(state)).font(.caption.weight(.medium))
                    .foregroundStyle(["failed","outcome_unknown","not_sent"].contains(state) ? Color.orange : .secondary)
                if let time = call["createdAt"] as? Int {
                    Text(Date(timeIntervalSince1970:TimeInterval(time)).formatted(date:.abbreviated,time:.shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if call["canRefreshTask"] as? Bool == true, let id = call["receiptID"] as? String {
                    Button(refreshingTask == id ? "正在查询…" : "查询原任务") {
                        refreshingTask = id
                        model.request(["action":"refreshCall","receiptID":id]) { result in
                            refreshingTask = nil
                            if case .failure(let failure) = result {
                                error = (failure as? Failure)?.message ?? "无法查询原任务"
                            } else { refresh() }
                        }
                    }.disabled(refreshingTask != nil)
                }
            }
            if let task = call["upstreamTask"] as? String {
                Text("上游任务 " + task).font(.system(.caption,design:.monospaced))
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let percent = call["progressPercent"] as? Double, ["submitted","running"].contains(state) {
                ProgressView(value:percent,total:100) {
                    Text("上游进度 \(percent.formatted(.number.precision(.fractionLength(0))))%")
                }.font(.caption).tint(accent)
            }
            if ["sending","submitted","running"].contains(state), let received = call["bytesReceived"] as? Int {
                Text("已接收 " + ByteCountFormatter.string(fromByteCount:Int64(received),countStyle:.file))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let errors = call["assetErrors"] as? [String], !errors.isEmpty {
                Text("\(errors.count) 个媒体文件未能保存").font(.caption).foregroundStyle(.secondary)
            }
            if let issue = call["trackingIssue"] as? String {
                Text(trackingMessage(issue)).font(.caption).foregroundStyle(.secondary)
            } else if state == "outcome_unknown" {
                Text("先查询原任务或确认上游结果。").font(.caption).foregroundStyle(.secondary)
            } else if call["retryable"] as? Bool == true {
                Text("可由 Agent 重试").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ state: String) -> String {
        switch state {
        case "queued": return "等待出站"
        case "sending": return "调用中"
        case "submitted": return "上游已接收"
        case "running": return "上游生成中"
        case "awaiting_approval": return "等待授权"
        case "succeeded": return "已完成"
        case "not_sent": return "未出站"
        case "failed": return "失败"
        case "outcome_unknown": return "结果待确认"
        default: return "状态未知"
        }
    }

    private func trackingMessage(_ issue: String) -> String {
        switch issue {
        case "task_query_not_authorized": return "已暂停查询。可在资源编辑页恢复查询权限。"
        case "task_resource_changed": return "原资源或查询配置已改变。请保留任务编号。"
        case "task_tracking_expired": return "自动查询已满 24 小时。可凭任务编号查询原结果。"
        case "keychain_access_denied": return "等待恢复此资源的钥匙串访问。"
        default: return "暂时无法读取上游状态，稍后会查询原任务。"
        }
    }

    private func refresh() {
        guard !loading, model.online else {
            if !model.online { error = model.status }
            return
        }
        loading = true
        model.request(["action":"calls"]) { result in
            loading = false
            switch result {
            case .success(let value):
                calls = value["calls"] as? [Object] ?? []
                if !openedInitialChannel {
                    let newestAsset = calls
                        .filter { !GenerationAsset.from($0).isEmpty }
                        .max { ($0["createdAt"] as? Int ?? 0) < ($1["createdAt"] as? Int ?? 0) }
                    if let uri = newestAsset?["uri"] as? String ?? channels.first?.id {
                        opened.insert(uri)
                        openedInitialChannel = true
                    }
                }
                error = ""
            case .failure(let failure):
                error = (failure as? Failure)?.message ?? "无法读取调用状态"
            }
        }
    }
}

private struct GenerationAsset: Identifiable {
    let file: URL
    let size: Int64?
    let kind: Kind

    enum Kind {
        case image, video, audio, file

        var title: String {
            switch self {
            case .image: return "图片"
            case .video: return "视频"
            case .audio: return "音频"
            case .file: return "文件"
            }
        }
    }

    var id: URL { file }

    init?(_ response: Object) {
        guard let path = response["file"] as? String, path.hasPrefix("/") else { return nil }
        file = URL(fileURLWithPath:path)
        size = (response["bytes"] as? NSNumber)?.int64Value
        let type = response["mediaType"] as? String ?? response["contentType"] as? String ?? ""
        switch type.split(separator:"/").first {
        case "image": kind = .image
        case "video": kind = .video
        case "audio": kind = .audio
        default: kind = .file
        }
    }

    static func from(_ call: Object) -> [Self] {
        let files = call["assets"] as? [Object] ?? (call["asset"] as? Object).map { [$0] } ?? []
        var seen = Set<URL>()
        return files.compactMap(Self.init).filter { seen.insert($0.file).inserted }
    }
}

private enum GenerationFrame {
    private static let thumbnails: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 96
        return cache
    }()
    private static let imageQueue = DispatchQueue(label:"org.keyport.asset-thumbnails",qos:.userInitiated)

    static func load(_ asset: GenerationAsset) async -> CGImage? {
        if let cached = thumbnails.object(forKey:asset.file as NSURL) { return cached }
        let frame: CGImage?
        switch asset.kind {
        case .image:
            frame = await withCheckedContinuation { result in
                imageQueue.async {
                    let source = CGImageSourceCreateWithURL(asset.file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary)
                    let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                   kCGImageSourceCreateThumbnailWithTransform:true,
                                   kCGImageSourceThumbnailMaxPixelSize:512] as CFDictionary
                    result.resume(returning:source.flatMap { CGImageSourceCreateThumbnailAtIndex($0,0,options) })
                }
            }
        case .video:
            let generator = AVAssetImageGenerator(asset:AVURLAsset(url:asset.file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width:512,height:512)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            if let first = try? await generator.image(at:.zero) {
                frame = first.image
            } else if !Task.isCancelled {
                // 某些容器的首个视频采样晚于零点，例如音轨先于画面开始。
                generator.requestedTimeToleranceAfter = .positiveInfinity
                frame = (try? await generator.image(at:.zero))?.image
            } else { frame = nil }
        case .audio, .file: frame = nil
        }
        if let frame { thumbnails.setObject(frame,forKey:asset.file as NSURL,cost:frame.bytesPerRow * frame.height) }
        return frame
    }
}

private struct GenerationAssetView: View {
    let asset: GenerationAsset
    @Binding var playingFile: URL?
    @State private var frame: CGImage?
    @State private var loaded = false
    @State private var fileExists = true

    private var isPlaying: Bool { playingFile == asset.file }
    private var isVisual: Bool { asset.kind == .image || asset.kind == .video }

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            if isVisual {
                if isPlaying {
                    GenerationInlinePlayer(file:asset.file,showsPicture:true)
                        .frame(height:126)
                } else if asset.kind == .video && fileExists {
                    Button { playingFile = asset.file } label: {
                        poster.overlay {
                            Image(systemName:"play.fill").font(.system(size:14,weight:.semibold))
                                .foregroundStyle(.white).padding(11).background(.black.opacity(0.65),in:Circle())
                        }
                    }.buttonStyle(.plain).accessibilityLabel("播放视频").accessibilityHint("当前画面为视频首帧")
                } else { poster }
            } else if isPlaying {
                GenerationInlinePlayer(file:asset.file,showsPicture:false).frame(height:32)
            }
            HStack(spacing:6) {
                if asset.kind == .audio && fileExists && !isPlaying {
                    Button { playingFile = asset.file } label: { Image(systemName:"play.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("播放音频")
                }
                Text(asset.kind.title).font(.caption.weight(.medium))
                if let size = asset.size {
                    Text(ByteCountFormatter.string(fromByteCount:size,countStyle:.file))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:3)
                if isPlaying {
                    Button { playingFile = nil } label: { Image(systemName:"xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("关闭播放器").help("关闭播放器")
                }
                if fileExists {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([asset.file]) } label: {
                        Image(systemName:"folder")
                    }.buttonStyle(.borderless).accessibilityLabel("在访达显示").help("在访达显示\n" + asset.file.path)
                }
            }
        }
        .task(id:asset.file) {
            fileExists = FileManager.default.fileExists(atPath:asset.file.path)
            frame = fileExists && isVisual ? await GenerationFrame.load(asset) : nil
            loaded = true
        }
        .onDisappear { if isPlaying { playingFile = nil } }
    }

    private var poster: some View {
        ZStack {
            RoundedRectangle(cornerRadius:8).fill(.primary.opacity(0.055))
            if let frame {
                Image(frame,scale:1,label:Text(asset.kind == .video ? "视频首帧" : "生成图片"))
                    .resizable().scaledToFit()
            } else if !loaded {
                ProgressView().controlSize(.small).accessibilityLabel("正在载入画面")
            } else {
                Image(systemName:fileExists ? "photo" : "questionmark.folder")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(fileExists ? "无法显示画面" : "文件已移走")
            }
        }.frame(height:126).clipShape(RoundedRectangle(cornerRadius:8))
    }
}

private struct GenerationInlinePlayer: View {
    let file: URL
    let showsPicture: Bool
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var position = 0.0
    @State private var duration = 0.0
    private let timer = Timer.publish(every:0.25,on:.main,in:.common).autoconnect()

    var body: some View {
        VStack(spacing:4) {
            if showsPicture {
                GenerationVideoSurface(player:player)
                    .clipShape(RoundedRectangle(cornerRadius:8))
                    .accessibilityLabel("视频画面")
            }
            HStack(spacing:8) {
                Button(action:togglePlayback) {
                    Image(systemName:isPlaying ? "pause.fill" : "play.fill")
                        .frame(width:18,height:20)
                }.buttonStyle(.borderless).disabled(player == nil)
                    .accessibilityLabel(isPlaying ? "暂停" : "继续播放")
                Slider(value:Binding(get:{ position },set:seek),in:0...max(duration,1))
                    .controlSize(.small).disabled(duration <= 0).accessibilityLabel("播放进度")
            }
        }
        .task {
            let asset = AVURLAsset(url:file)
            let current = AVPlayer(playerItem:AVPlayerItem(asset:asset))
            player = current
            current.play()
            isPlaying = true
            if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
                duration = seconds
            }
        }
        .onReceive(timer) { _ in
            if let seconds = player?.currentTime().seconds, seconds.isFinite {
                position = min(max(0,seconds),max(duration,1))
                if duration > 0 && seconds >= duration - 0.05 { isPlaying = false }
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying { player.pause() }
        else {
            if duration > 0 && position >= duration - 0.05 { seek(0) }
            player.play()
        }
        isPlaying.toggle()
    }

    private func seek(_ seconds: Double) {
        position = seconds
        player?.seek(to:CMTime(seconds:seconds,preferredTimescale:600))
    }
}

private struct GenerationVideoSurface: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer()
        layer.backgroundColor = NSColor.black.cgColor
        view.wantsLayer = true
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView,context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
