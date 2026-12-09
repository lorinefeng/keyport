import AppKit
import AVFoundation
import ImageIO
import QuickLook
import SwiftUI

enum GenerationFilter: String, Hashable, CaseIterable {
    case all, active, failed, assets, archived

    var title: String {
        switch self {
        case .all: return L("全部")
        case .active: return L("进行中")
        case .failed: return L("失败")
        case .assets: return L("有产物")
        case .archived: return L("已归档")
        }
    }
}

@MainActor struct GenerationDashboard: View {
    @ObservedObject var model: Model
    @ReducedMotion private var reduceMotion
    let accent: Color
    @Binding var opened: Set<String>
    @Binding var openedInitialChannel: Bool
    let openGallery: (ProjectGallerySource) -> Void
    @State private var playingFile: URL?
    @State private var taskError = ""
    @State private var refreshingTasks = Set<String>()
    @State private var showingFailure: String?
    @State private var managingArchive = false
    @State private var archiveFeedback: String?
    @State private var undoArchive: (uri: String, batch: String)?
    @State private var trashedFiles = Set<URL>()
    @State private var visibleChannels = Set<String>()
    @State private var deletedProject: ProjectFolderData?
    @State private var changingProjects = false

    private struct Channel: Identifiable {
        let id: String
        let name: String
        let calls: [Object]
        var inProgress: Int {
            calls.filter { ["queued","sending","submitted","running"].contains($0["state"] as? String ?? "") }.count
        }
    }

    @ViewBuilder private var projectShelf: some View {
        if !model.projects.isEmpty || deletedProject != nil {
            VStack(alignment:.leading,spacing:9) {
                Text(L("项目")).font(.headline)
                if let deletedProject {
                    KeyPortBanner(L("已删除文件夹 %@",deletedProject.name),tone:.success) {
                        Button(L("撤销")) { changeProject(deletedProject,deleted:false) }
                            .buttonStyle(KeyPortButtonStyle(compact:true)).disabled(changingProjects || !model.online)
                    }.transition(.drop(reduced:reduceMotion))
                }
                if !model.projects.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing:16) {
                            ForEach(model.projects.compactMap(ProjectFolderData.init),id:\.id) { project in
                                GeometryReader { geometry in
                                    let frame = geometry.frame(in:.named(ProjectGallerySource.coordinateSpace))
                                    let calls = model.projectCovers[project.id] ?? []
                                    ZStack(alignment:.bottomTrailing) {
                                        Button {
                                            openGallery(ProjectGallerySource(project:project,frame:frame))
                                        } label: {
                                            ProjectFolder(project:project,assets:projectCovers(calls))
                                        }
                                        .buttonStyle(ProjectFolderPressStyle())
                                        .accessibilityLabel(project.name)
                                        .accessibilityHint(L("打开项目图库"))
                                        .contextMenu { deleteProjectButton(project) }
                                        Menu {
                                            deleteProjectButton(project)
                                        } label: {
                                            Image(systemName:"ellipsis").font(.system(size:12,weight:.semibold))
                                                .foregroundStyle(.inkSoft).frame(width:20,height:20)
                                        }
                                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                        .accessibilityLabel(L("%@ 文件夹选项",project.name))
                                        .padding(.trailing,12).padding(.bottom,13)
                                    }
                                }
                                .frame(width:ProjectFolder.size.width,height:ProjectFolder.size.height)
                            }
                        }.padding(.horizontal,4).padding(.vertical,9)
                    }.frame(height:ProjectFolder.size.height + 18)
                }
            }
        }
    }

    private func deleteProjectButton(_ project: ProjectFolderData) -> some View {
        Button(L("删除项目文件夹"),role:.destructive) { changeProject(project,deleted:true) }
            .disabled(changingProjects || !model.online)
    }

    private func projectCovers(_ calls: [Object]) -> [GenerationAsset] {
        var seen = Set<URL>()
        return Array(calls.flatMap(GenerationAsset.from)
            .filter { ($0.kind == .image || $0.kind == .video) && !trashedFiles.contains($0.file)
                && seen.insert($0.file).inserted }.prefix(3))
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
        Dictionary(grouping:model.generationCalls ?? []) { $0["uri"] as? String ?? "" }.compactMap { uri, rows in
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

    private var initialChannel: String? {
        guard !openedInitialChannel, let calls = model.generationCalls else { return nil }
        let newestAsset = calls
            .filter { !GenerationAsset.from($0).isEmpty }
            .max { ($0["createdAt"] as? Int ?? 0) < ($1["createdAt"] as? Int ?? 0) }
        return newestAsset?["uri"] as? String ?? channels.first?.id
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            projectShelf
            if model.generationFilter == .archived {
                Text(L("已归档的记录")).font(.headline)
            } else {
                KeyPortChoiceRow(values:GenerationFilter.allCases.filter { $0 != .archived },selection:model.generationFilter,
                                 spacing:2,inset:EdgeInsets(top:5,leading:12,bottom:5,trailing:12)) { filter in
                    model.selectGenerationFilter(filter)
                } content: { filter, _ in
                    Text(filter.title).font(.system(size:12,weight:.medium))
                }
                .keyportTrack()
                .accessibilityElement(children:.contain).accessibilityLabel(L("筛选调用记录"))
            }
            if let archiveFeedback {
                KeyPortBanner(L(archiveFeedback),tone:.success) {
                    if let undoArchive {
                        Button(L("撤销归档")) {
                            changeArchive(uri:undoArchive.uri,restore:true,batch:undoArchive.batch)
                        }.buttonStyle(KeyPortButtonStyle(compact:true)).disabled(managingArchive || !model.online)
                    }
                }.transition(.drop(reduced:reduceMotion))
            }
            if model.generationRefreshFailed {
                KeyPortBanner(model.generationCalls == nil ? "暂时无法读取调用记录，正在重试" : "暂时无法刷新，正在显示上次的记录",
                              tone:.pending)
                    .transition(.drop(reduced:reduceMotion))
            }
            if !taskError.isEmpty {
                KeyPortBanner(L(taskError),tone:.failure).transition(.drop(reduced:reduceMotion))
            }
            if model.generationCalls == nil {
                if !model.generationRefreshFailed {
                    KeyPortWaitingLabel(L("正在读取调用状态…")).font(.callout).foregroundStyle(.inkSoft)
                }
            } else if channels.isEmpty {
                Text(emptyLabel).font(.headline).padding(.vertical,12)
            }
            ForEach(channels) { channel in
                let open = opened.contains(channel.id)
                VStack(spacing:0) {
                    HStack(spacing:0) {
                        Button {
                            withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) {
                                if !opened.insert(channel.id).inserted { opened.remove(channel.id) }
                            }
                        } label: {
                            HStack(spacing:12) {
                                DisclosureChevron(expanded:open,size:10)
                                    .foregroundStyle(.inkSoft)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(channel.name).font(.headline)
                                    Text(channel.id).font(.system(.caption,design:.monospaced)).foregroundStyle(.inkSoft)
                                }
                                Spacer()
                                if channel.inProgress > 0 {
                                    Text(L("%d 项进行中",channel.inProgress)).font(.callout).foregroundStyle(accent)
                                }
                                Text(L("%d 条记录",channel.calls.count)).font(.caption).foregroundStyle(.inkSoft)
                            }.padding(14).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if model.generationFilter == .archived || channel.calls.contains(where:{ $0["canArchive"] as? Bool == true }) {
                            Menu {
                                if model.generationFilter == .archived {
                                    Button(L("恢复该渠道记录")) { changeArchive(uri:channel.id,restore:true) }
                                } else {
                                    Button(L("归档已结束的记录")) { changeArchive(uri:channel.id) }
                                }
                            } label: {
                                Image(systemName:"ellipsis").frame(width:24,height:24)
                            }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .padding(.trailing,12)
                            .accessibilityLabel(L("%@ 渠道记录选项",channel.name))
                            .disabled(managingArchive || !model.online)
                        }
                    }
                    if open {
                        LazyVStack(spacing:0) {
                            ForEach(channel.calls.compactMap(Receipt.init)) { receipt in
                                KeyPortDivider()
                                callRow(receipt.call)
                            }
                        }
                    }
                }
                .keyportCard()
                .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:open)
            }
        }
        .onAppear {
            openInitialChannel(initialChannel)
            visibleChannels = Set(channels.map(\.id))
            model.refreshGenerationCalls()
        }
        .onChange(of:initialChannel,perform:openInitialChannel)
        .onChange(of:model.generationFilter) { filter in
            if filter != .all { opened.formUnion(channels.map(\.id)) }
        }
        .onChange(of:channels.map(\.id)) { ids in
            let next = Set(ids)
            if model.generationFilter != .all { opened.formUnion(next.subtracting(visibleChannels)) }
            visibleChannels = next
        }
        .onChange(of:model.online) { if $0 { model.refreshGenerationCalls() } }
        .onReceive(DistributedNotificationCenter.default().publisher(for:projectNotification)) { _ in
            model.refreshGenerationCalls(afterMutation:true)
        }
        .task(id:model.generationRefreshRevision) {
            do {
                try await Task.sleep(nanoseconds:model.generationRefreshInterval * 1_000_000_000)
                guard !Task.isCancelled else { return }
                model.refreshGenerationCalls()
            } catch { /* 切页或请求完成时，重新安排下一次刷新。 */ }
        }
    }

    private func changeProject(_ project: ProjectFolderData,deleted: Bool) {
        changingProjects = true
        taskError = ""
        model.request(["action":deleted ? "projectDelete" : "projectRestore","projectID":project.id]) { result in
            changingProjects = false
            switch result {
            case .success:
                withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) { deletedProject = deleted ? project : nil }
                model.refreshGenerationCalls(afterMutation:true)
            case .failure(let failure):
                taskError = (failure as? Failure)?.message ?? "操作失败"
            }
        }
    }

    private var emptyLabel: String {
        switch model.generationFilter {
        case .all: return L("暂无调用和产物")
        case .active: return L("暂无进行中的任务")
        case .failed: return L("暂无失败或待确认的调用")
        case .assets: return L("暂无带产物的记录")
        case .archived: return L("暂无已归档记录")
        }
    }

    private func changeArchive(uri: String,restore: Bool = false,batch: String? = nil,receipt: String? = nil) {
        var request: Object = ["action":restore ? "restoreGeneration" : "archiveGeneration","uri":uri]
        request["batch"] = batch
        request["receiptID"] = receipt
        managingArchive = true
        taskError = ""
        model.request(request) { result in
            managingArchive = false
            switch result {
            case .success(let answer):
                let count = answer["count"] as? Int ?? 0
                if count == 0 {
                    archiveFeedback = restore ? "没有待恢复的记录" : "没有可归档的已结束记录"
                } else {
                    archiveFeedback = restore ? "已恢复 \(count) 条记录" : "已归档 \(count) 条记录"
                    if !restore, let batchID = answer["batch"] as? String { undoArchive = (uri,batchID) }
                    if restore { undoArchive = nil }
                }
                model.refreshGenerationCalls(afterMutation:true)
            case .failure:
                taskError = restore ? "暂时无法恢复记录，请重试" : "暂时无法归档记录，请重试"
            }
        }
    }

    private func callRow(_ call: Object) -> some View {
        let assets = GenerationAsset.from(call)
        return HStack(alignment:.top,spacing:18) {
            callDetails(call).frame(maxWidth:.infinity,alignment:.leading)
            if !assets.isEmpty {
                VStack(alignment:.trailing,spacing:10) {
                    ForEach(assets) { asset in
                        GenerationAssetView(asset:asset,playingFile:$playingFile,removed:trashedFiles.contains(asset.file),
                                            canTrash:model.online && asset.mayBeManaged,
                                            moveToTrash:{ trash(asset,from:call) },
                                            showError:{ taskError = $0 })
                    }
                }.frame(width:208)
            }
        }.padding(.horizontal,14).padding(.vertical,11)
    }

    private func callDetails(_ call: Object) -> some View {
        let state = call["state"] as? String ?? ""
        let id = call["receiptID"] as? String ?? ""
        return VStack(alignment:.leading,spacing:7) {
            HStack {
                Text(operationTitle(call["operation"] as? String ?? "")).font(.callout.weight(.medium))
                Text(call["client"] as? String ?? L("本机调用")).font(.caption).foregroundStyle(.inkSoft)
            }
            HStack {
                if ["sending","running"].contains(state), call["progressPercent"] == nil { KeyPortDotSpinner(size:14) }
                Text(label(state)).font(.caption.weight(.medium))
                    .foregroundStyle(["failed","outcome_unknown","not_sent"].contains(state) ? KeyPortColor.cinnabar : KeyPortColor.inkSoft)
                if let time = call["createdAt"] as? Int {
                    Text(Date(timeIntervalSince1970:TimeInterval(time)).formatted(date:.abbreviated,time:.shortened))
                        .font(.caption).foregroundStyle(.inkSoft)
                }
                if call["canRefreshTask"] as? Bool == true, !id.isEmpty {
                    Button {
                        refreshingTasks.insert(id)
                        taskError = ""
                        model.request(["action":"refreshCall","receiptID":id]) { result in
                            refreshingTasks.remove(id)
                            if case .failure(let failure) = result {
                                taskError = (failure as? Failure)?.message ?? "无法查询原任务"
                            } else { model.refreshGenerationCalls(afterMutation:true) }
                        }
                    } label: {
                        let waiting = refreshingTasks.contains(id)
                        KeyPortWaitingLabel(waiting ? L("正在查询…") : L("查询原任务"),waiting:waiting)
                    }.disabled(refreshingTasks.contains(id) || !model.online)
                }
                if model.generationFilter == .archived {
                    Button(L("恢复")) {
                        if let uri = call["uri"] as? String { changeArchive(uri:uri,restore:true,receipt:id) }
                    }.buttonStyle(.borderless).disabled(managingArchive || !model.online)
                }
            }
            if ["failed","not_sent","outcome_unknown"].contains(state) {
                Button(showingFailure == id ? L("收起原因") : L("查看原因")) {
                    showingFailure = showingFailure == id ? nil : id
                }.buttonStyle(.borderless).font(.caption)
                if showingFailure == id {
                    Text(failureReason(call,state:state)).font(.caption).foregroundStyle(.inkSoft)
                        .textSelection(.enabled)
                }
            }
            if let task = call["upstreamTask"] as? String {
                Text(L("上游任务 %@",task)).font(.system(.caption,design:.monospaced))
                    .foregroundStyle(.inkSoft).textSelection(.enabled)
            }
            if state == "succeeded", call["projectID"] == nil, !id.isEmpty, !GenerationAsset.from(call).isEmpty,
               !model.projects.isEmpty {
                Menu(L("归入项目")) {
                    ForEach(model.projects.compactMap(ProjectFolderData.init),id:\.id) { project in
                        Button(project.name) {
                            model.request(["action":"projectAssign","receiptID":id,"projectID":project.id]) { result in
                                if case .failure(let failure) = result {
                                    taskError = (failure as? Failure)?.message ?? "操作失败"
                                } else { model.refreshGenerationCalls(afterMutation:true) }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().font(.caption).disabled(!model.online)
            }
            if let percent = call["progressPercent"] as? Double, ["submitted","running"].contains(state) {
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(L("上游进度"))
                        Spacer()
                        KeyPortProgressPercent(fraction:percent/100)
                    }
                    KeyPortProgressTrack(fraction:percent/100,accent:accent)
                }.font(.caption).foregroundStyle(.inkSoft)
            }
            if ["sending","submitted","running"].contains(state), let received = call["bytesReceived"] as? Int {
                Text(L("已接收 %@",ByteCountFormatter.string(fromByteCount:Int64(received),countStyle:.file)))
                    .font(.caption).foregroundStyle(.inkSoft)
            }
            if let errors = call["assetErrors"] as? [String], !errors.isEmpty {
                Text(L("%d 个媒体文件未能保存",errors.count)).font(.caption).foregroundStyle(.inkSoft)
                if errors.contains("asset_link_forbidden") {
                    Text("服务商拒绝下载该文件。先核对原结果，避免重复提交。")
                        .font(.caption).foregroundStyle(.inkSoft)
                } else if errors.contains("asset_too_large") {
                    Text("媒体文件超过此操作的大小上限。").font(.caption).foregroundStyle(.inkSoft)
                }
            }
            if let issue = call["trackingIssue"] as? String {
                Text(trackingMessage(issue)).font(.caption).foregroundStyle(.inkSoft)
            } else if state == "outcome_unknown", !(call["canRefreshTask"] as? Bool ?? false) {
                Text("请先在服务商处确认原任务结果。").font(.caption).foregroundStyle(.inkSoft)
            }
        }
    }

    private func failureReason(_ call: Object,state: String) -> String {
        if state == "outcome_unknown" {
            return call["canRefreshTask"] as? Bool == true
                ? "没有收到最终结果。查询原任务可以确认状态并取回产物。"
                : "没有收到最终结果。上游可能仍在执行，提交新任务前请先确认原请求。"
        }
        switch call["code"] as? String {
        case "gateway_restarted": return "网关在请求发出前重启了。"
        case "upstream_auth": return "服务商拒绝了 API Key。可到资源编辑页检查凭证。"
        case "upstream_rate_limit": return "服务商暂时限制了请求频率或用量。"
        case "token_quota_exceeded": return "这个资源已达到累计 Token 上限。"
        case "token_usage_unconfirmed": return "上一笔调用的用量仍待确认。"
        case "keychain_access_denied","credential_required": return "网关无法读取这个资源的 API Key。"
        case "upstream_format": return "服务商返回的数据与资源定义的格式不符。"
        case "upstream_timeout": return "服务商在请求时限内没有返回结果。"
        default:
            if state == "not_sent" { return "请求在发往服务商前失败了。" }
            return "服务商报告任务失败，未返回可展示的详情。"
        }
    }

    private func trash(_ asset: GenerationAsset,from call: Object) {
        guard let receipt = call["receiptID"] as? String else { return }
        taskError = ""
        model.request(["action":"trashGenerationAsset","receiptID":receipt,"file":asset.file.path]) { result in
            switch result {
            case .success:
                if playingFile == asset.file { playingFile = nil }
                trashedFiles.insert(asset.file)
            case .failure(let error):
                taskError = (error as? Failure)?.message ?? "无法将文件移到废纸篓"
            }
        }
    }

    private func label(_ state: String) -> String {
        switch state {
        case "queued": return L("等待出站")
        case "sending": return L("调用中")
        case "submitted": return L("上游已接收")
        case "running": return L("上游生成中")
        case "awaiting_approval": return L("等待授权")
        case "succeeded": return L("已完成")
        case "not_sent": return L("未出站")
        case "failed": return L("失败")
        case "outcome_unknown": return L("结果待确认")
        default: return L("状态未知")
        }
    }

    private func trackingMessage(_ issue: String) -> String {
        switch issue {
        case "task_query_not_authorized": return "已暂停查询。可在资源编辑页恢复查询权限。"
        case "task_resource_changed": return "原资源或查询配置已改变。请保留任务编号。"
        case "task_tracking_expired": return "自动查询已满 24 小时。可凭任务编号查询原结果。"
        case "keychain_access_denied": return "macOS 暂未允许读取此资源保存的凭证。"
        default: return "暂时无法读取上游状态，稍后会查询原任务。"
        }
    }

    private func openInitialChannel(_ uri: String?) {
        guard !openedInitialChannel, let uri else { return }
        opened.insert(uri)
        openedInitialChannel = true
    }
}

private struct GenerationAsset: Identifiable {
    let file: URL
    let size: Int64?
    let kind: Kind
    let name: String?

    enum Kind {
        case image, video, audio, file

        var title: String {
            switch self {
            case .image: return L("图片")
            case .video: return L("视频")
            case .audio: return L("音频")
            case .file: return L("文件")
            }
        }
    }

    var id: URL { file }
    var mayBeManaged: Bool {
        file.deletingLastPathComponent().lastPathComponent == "assets" &&
            UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil
    }

    init?(_ response: Object) {
        guard let path = response["file"] as? String, path.hasPrefix("/") else { return nil }
        file = URL(fileURLWithPath:path)
        if let name = response["name"] as? String, !name.isEmpty,
           URL(fileURLWithPath:name).lastPathComponent == name,
           UUID(uuidString:URL(fileURLWithPath:name).deletingPathExtension().lastPathComponent) == nil {
            self.name = name
        } else { name = nil }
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
    let removed: Bool
    let canTrash: Bool
    let moveToTrash: () -> Void
    let showError: (String) -> Void
    @State private var frame: CGImage?
    @State private var loaded = false
    @State private var fileExists = false
    @State private var duration: Int?
    @State private var confirmingTrash = false

    private var isPlaying: Bool { playingFile == asset.file }
    private var isVisual: Bool { asset.kind == .image || asset.kind == .video }
    private var available: Bool { fileExists && !removed }
    private var displayName: String { asset.name ?? asset.kind.title }

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            if isVisual {
                if available && isPlaying {
                    GenerationInlinePlayer(file:asset.file,showsPicture:true)
                        .frame(height:126)
                } else if asset.kind == .video && available {
                    Button { playingFile = asset.file } label: {
                        poster.overlay {
                            Image(systemName:"play.fill").font(.system(size:14,weight:.semibold))
                                .foregroundStyle(.white).padding(11).background(.black.opacity(0.65),in:Circle())
                        }
                    }.buttonStyle(.plain).accessibilityLabel(L("播放视频")).accessibilityHint(L("当前画面为视频首帧"))
                        .onDrag(fileProvider)
                } else if available {
                    poster.onDrag(fileProvider)
                } else { poster }
            } else if available && isPlaying {
                GenerationInlinePlayer(file:asset.file,showsPicture:false).frame(height:32)
            }
            HStack(spacing:6) {
                if asset.kind == .audio && available && !isPlaying {
                    Button { playingFile = asset.file } label: { Image(systemName:"play.circle") }
                        .buttonStyle(.borderless).accessibilityLabel(L("播放音频"))
                }
                if available { fileLabel.onDrag(fileProvider) }
                else { fileLabel }
                Spacer(minLength:3)
                if available && isPlaying {
                    Button { playingFile = nil } label: { Image(systemName:"xmark") }
                        .buttonStyle(.borderless).accessibilityLabel(L("关闭播放器")).help(L("关闭播放器"))
                }
                if available {
                    Button(action:saveCopy) { Image(systemName:"square.and.arrow.down") }
                        .buttonStyle(.borderless).accessibilityLabel(L("另存产物")).help(L("另存为…"))
                    Menu {
                        Button(L("在访达显示")) { NSWorkspace.shared.activateFileViewerSelecting([asset.file]) }
                        if canTrash {
                            Divider()
                            Button(L("移到废纸篓"),role:.destructive) { confirmingTrash = true }
                        }
                    } label: { Image(systemName:"ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("产物选项 %@",displayName))
                }
            }
        }
        .task(id:asset.file) {
            fileExists = FileManager.default.fileExists(atPath:asset.file.path)
            frame = fileExists && isVisual ? await GenerationFrame.load(asset) : nil
            loaded = true
            if fileExists && asset.kind == .audio,
               let time = try? await AVURLAsset(url:asset.file).load(.duration),
               time.seconds.isFinite, time.seconds >= 0, time.seconds < Double(Int.max) {
                duration = Int(time.seconds.rounded(.up))
            }
        }
        .onDisappear { if isPlaying { playingFile = nil } }
        .confirmationDialog(L("将「%@」移到废纸篓？",displayName),isPresented:$confirmingTrash,titleVisibility:.visible) {
            Button(L("移到废纸篓"),role:.destructive,action:moveToTrash)
            Button(L("取消"),role:.cancel) {}
        } message: {
            Text("调用记录和用量会保留。文件可从访达的废纸篓恢复。")
        }
    }

    private var fileLabel: some View {
        VStack(alignment:.leading,spacing:2) {
            Text(displayName).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
            if loaded && !available {
                Text(L("文件已移走")).font(.caption2).foregroundStyle(.inkSoft)
            } else {
                let details = [duration.map { String(format:"%d:%02d",$0/60,$0%60) },
                               asset.size.map { ByteCountFormatter.string(fromByteCount:$0,countStyle:.file) }]
                    .compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator:" · ")).font(.caption2).foregroundStyle(.inkSoft)
                }
            }
        }
        .help(asset.name ?? asset.kind.title)
    }

    private func fileProvider() -> NSItemProvider {
        let provider = NSItemProvider(contentsOf:asset.file) ?? NSItemProvider(object:asset.file as NSURL)
        provider.suggestedName = asset.name ?? asset.file.lastPathComponent
        return provider
    }

    private func saveCopy() {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = asset.name ?? asset.file.lastPathComponent
        let original = asset.file
        dialog.begin { result in
            guard result == .OK, let destination = dialog.url, destination != original else { return }
            DispatchQueue.global(qos:.userInitiated).async {
                do {
                    let files = FileManager.default
                    if files.fileExists(atPath:destination.path) {
                        let staging = destination.deletingLastPathComponent().appendingPathComponent(".keyport-" + UUID().uuidString)
                        defer { try? files.removeItem(at:staging) }
                        try files.copyItem(at:original,to:staging)
                        _ = try files.replaceItemAt(destination,withItemAt:staging)
                    } else {
                        try files.copyItem(at:original,to:destination)
                    }
                } catch {
                    DispatchQueue.main.async { showError("另存失败，请确认原文件仍在且目标文件夹可写。") }
                }
            }
        }
    }

    private var poster: some View {
        ZStack {
            RoundedRectangle(cornerRadius:8).fill(.primary.opacity(0.055))
            if let frame, available {
                Image(frame,scale:1,label:Text(asset.kind == .video ? L("视频首帧") : L("生成图片")))
                    .resizable().scaledToFit()
            } else if !loaded {
                KeyPortDotSpinner(size:28,label:L("正在载入画面"))
            } else {
                Image(systemName:available ? "photo" : "questionmark.folder")
                    .foregroundStyle(.inkSoft)
                    .accessibilityLabel(available ? L("无法显示画面") : L("文件已移走"))
            }
        }
        .frame(height:126)
        .clipShape(RoundedRectangle(cornerRadius:8))
        // 画面载入完成时扫过一道光，像照片显影。
        .keyportShine(loaded && frame != nil,duration:0.8)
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
                    .accessibilityLabel(L("视频画面"))
            }
            HStack(spacing:8) {
                Button(action:togglePlayback) {
                    Image(systemName:isPlaying ? "pause.fill" : "play.fill")
                        .frame(width:18,height:20)
                }.buttonStyle(.borderless).disabled(player == nil)
                    .accessibilityLabel(isPlaying ? L("暂停") : L("继续播放"))
                Slider(value:Binding(get:{ position },set:seek),in:0...max(duration,1))
                    .controlSize(.small).disabled(duration <= 0).accessibilityLabel(L("播放进度"))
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

struct ProjectFolderData {
    let id: String
    let name: String
    init?(_ row: Object) {
        guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
        self.id = id
        self.name = name
    }
}

struct ProjectGallerySource {
    static let coordinateSpace = "KeyPort.projectGallery"
    let project: ProjectFolderData
    let frame: CGRect
}

@MainActor struct ProjectGalleryLayer: View {
    let model: Model
    let source: ProjectGallerySource?
    let close: () -> Void
    @ReducedMotion private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            if let source {
                let size = CGSize(width:min(900,geometry.size.width - 64),height:min(680,geometry.size.height - 72))
                let center = CGPoint(x:geometry.size.width / 2,y:geometry.size.height / 2)
                ZStack {
                    Color.black.opacity(0.54).contentShape(Rectangle())
                        .onTapGesture(perform:close)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    ProjectGallery(model:model,project:source.project,close:close)
                        .frame(width:size.width,height:size.height)
                        .transition(reduceMotion ? .opacity : .modifier(
                            active:ProjectGalleryTransform(scaleX:source.frame.width / size.width,
                                scaleY:source.frame.height / size.height,
                                x:source.frame.midX - center.x,y:source.frame.midY - center.y,opacity:0),
                            identity:ProjectGalleryTransform(scaleX:1,scaleY:1,x:0,y:0,opacity:1)
                        ))
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .allowsHitTesting(source != nil)
    }
}

private struct ProjectGalleryTransform: ViewModifier {
    let scaleX: CGFloat
    let scaleY: CGFloat
    let x: CGFloat
    let y: CGFloat
    let opacity: Double

    func body(content: Self.Content) -> some View {
        content.scaleEffect(x:scaleX,y:scaleY).offset(x:x,y:y).opacity(opacity)
    }
}

@MainActor private struct ProjectGallery: View {
    let model: Model
    let project: ProjectFolderData
    let close: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var assets = [GenerationAsset]()
    @State private var before: Object?
    @State private var loading = true
    @State private var failed = false
    @State private var preview: URL?
    @State private var available = true
    private let shape = RoundedRectangle(cornerRadius:22,style:.continuous)

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Text(project.name).font(.keyportPanelTitle).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !assets.isEmpty {
                    Button {
                        let existing = assets.map(\.file).filter { FileManager.default.fileExists(atPath:$0.path) }
                        // Files normally share KeyPort's asset folder. Reveal one selection per directory.
                        var folders = Set<URL>()
                        let representatives = existing.filter { folders.insert($0.deletingLastPathComponent()).inserted }
                        if representatives.isEmpty { available = false }
                        else { NSWorkspace.shared.activateFileViewerSelecting(representatives) }
                    } label: {
                        Label(L("在访达显示"),systemImage:"folder")
                    }
                    .buttonStyle(ProjectGalleryControl())
                }
                Button(action:close) {
                    Image(systemName:"xmark").font(.system(size:12,weight:.semibold)).frame(width:14,height:14)
                }
                .buttonStyle(ProjectGalleryControl())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L("关闭图库"))
            }
            .padding(.horizontal,21).padding(.vertical,15)
            Rectangle().fill(.white.opacity(0.09)).frame(height:1)
            if !available {
                Text(L("产物文件已移走")).font(.caption).foregroundStyle(.white.opacity(0.7)).padding(.top,12)
            }
            if assets.isEmpty && before == nil, !failed {
                Group {
                    if loading { KeyPortWaitingLabel(L("正在读取项目资产…")) }
                    else { Text(L("项目还没有图片或视频")) }
                }
                .foregroundStyle(.white.opacity(0.68))
                .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                galleryGrid
            }
        }
        .foregroundStyle(.white.opacity(0.93))
        .environment(\.colorScheme,.dark)
        .background {
            ZStack {
                if !reduceTransparency { Rectangle().fill(.regularMaterial) }
                shape.fill(Color(white:0.072).opacity(reduceTransparency ? 1 : 0.94))
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.18)).allowsHitTesting(false) }
        .shadow(color:.black.opacity(0.45),radius:36,x:0,y:18)
        .accessibilityElement(children:.contain)
        .accessibilityLabel(L("项目图库"))
        .quickLookPreview($preview)
        .onAppear { loadPage(initial:true) }
    }

    private var galleryGrid: some View {
        GeometryReader { geometry in
            let capacity = min(4,max(2,Int((geometry.size.width + 12) / 198)))
            let count = min(max(assets.count,1),capacity)
            let columns = Array(repeating:GridItem(.flexible(),spacing:12),count:count)
            ScrollView {
                LazyVStack(spacing:0) {
                    LazyVGrid(columns:columns,alignment:.center,spacing:12) {
                        ForEach(assets) { asset in
                            ProjectGalleryTile(asset:asset) { preview = asset.file }
                        }
                    }
                    .frame(maxWidth:count == 1 ? 460 : .infinity)
                    if failed {
                        VStack(spacing:10) {
                            Text(L("暂时无法读取项目资产")).foregroundStyle(.white.opacity(0.7))
                            Button(L("重试")) { loadPage() }.buttonStyle(ProjectGalleryControl())
                        }
                        .frame(maxWidth:.infinity).padding(18)
                    } else if before != nil {
                        KeyPortWaitingLabel(L("正在读取项目资产…"))
                            .foregroundStyle(.white.opacity(0.65)).frame(maxWidth:.infinity).padding(12)
                            .id(before?["id"] as? String)
                            .onAppear { loadPage() }
                    }
                }
            }
        }
        .padding(.horizontal,20).padding(.vertical,16)
    }

    private func loadPage(initial: Bool = false) {
        guard initial || !loading else { return }
        loading = true
        failed = false
        var request: Object = ["action":"projectAssetPage","projectID":project.id]
        request["before"] = before
        model.request(request) { response in
            loading = false
            guard case .success(let page) = response, let receipts = page["receipts"] as? [Object] else {
                failed = true
                return
            }
            var known = Set(assets.map(\.file))
            assets += receipts.flatMap(GenerationAsset.from).filter {
                ($0.kind == .image || $0.kind == .video) && known.insert($0.file).inserted &&
                    FileManager.default.fileExists(atPath:$0.file.path)
            }
            before = page["before"] as? Object
        }
    }
}

private struct ProjectGalleryControl: ButtonStyle {
    @ReducedMotion private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size:12,weight:.medium))
            .padding(.vertical,8).padding(.horizontal,10)
            .background(.white.opacity(configuration.isPressed ? 0.19 : 0.09),in:Capsule())
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:configuration.isPressed)
    }
}

@MainActor private struct ProjectGalleryTile: View {
    let asset: GenerationAsset
    let open: () -> Void
    @State private var image: CGImage?
    @State private var hovered = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        Button(action:open) {
            RoundedRectangle(cornerRadius:9).fill(Color.clear)
                .aspectRatio(4.0 / 3,contentMode:.fit)
                .overlay {
                    if let image {
                        Image(decorative:image,scale:1).resizable().scaledToFill()
                            .opacity(hovered ? 0.94 : 1)
                    } else {
                        Image(systemName:asset.kind == .video ? "play.rectangle" : "photo")
                            .foregroundStyle(.white.opacity(0.38))
                    }
                }
                .overlay(alignment:.bottomLeading) {
                    if asset.kind == .video {
                        Image(systemName:"play.fill").font(.system(size:10,weight:.semibold))
                            .padding(8).background(.black.opacity(0.64),in:Circle()).padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius:9))
                .contentShape(Rectangle())
        }
        .buttonStyle(ProjectFolderPressStyle())
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
        .accessibilityLabel(asset.name ?? asset.file.lastPathComponent)
        .accessibilityHint(L("预览原文件"))
        .task(id:asset.file) {
            let loaded = await GenerationFrame.load(asset)
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// Rear tab and front pocket share a bottom seam. The fronts lean at the hinge
/// while the media and rear wall stay on their own planes.
private struct ProjectFolderSilhouette: Shape {
    let front: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if front {
            path.move(to:CGPoint(x:2,y:64))
            path.addQuadCurve(to:CGPoint(x:17,y:48),control:CGPoint(x:1,y:48))
            path.addLine(to:CGPoint(x:65,y:48))
            path.addCurve(to:CGPoint(x:108,y:65),control1:CGPoint(x:87,y:48),control2:CGPoint(x:86,y:65))
            path.addLine(to:CGPoint(x:184,y:65))
            path.addQuadCurve(to:CGPoint(x:200,y:82),control:CGPoint(x:201,y:65))
            path.addLine(to:CGPoint(x:196,y:121))
            path.addQuadCurve(to:CGPoint(x:182,y:135),control:CGPoint(x:194,y:135))
            path.addLine(to:CGPoint(x:22,y:135))
            path.addQuadCurve(to:CGPoint(x:7,y:121),control:CGPoint(x:8,y:135))
        } else {
            path.move(to:CGPoint(x:5,y:46))
            path.addQuadCurve(to:CGPoint(x:20,y:31),control:CGPoint(x:5,y:31))
            path.addLine(to:CGPoint(x:85,y:31))
            path.addCurve(to:CGPoint(x:124,y:6),control1:CGPoint(x:102,y:31),control2:CGPoint(x:102,y:6))
            path.addLine(to:CGPoint(x:182,y:6))
            path.addQuadCurve(to:CGPoint(x:197,y:21),control:CGPoint(x:197,y:6))
            path.addLine(to:CGPoint(x:194,y:117))
            path.addQuadCurve(to:CGPoint(x:181,y:130),control:CGPoint(x:194,y:130))
            path.addLine(to:CGPoint(x:22,y:130))
            path.addQuadCurve(to:CGPoint(x:7,y:116),control:CGPoint(x:7,y:130))
        }
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX:rect.width / 202,y:rect.height / 137))
    }
}

private struct ProjectFolderPressStyle: ButtonStyle {
    @ReducedMotion private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.975 : 1)
            .offset(y:!reduceMotion && configuration.isPressed ? 2 : 0)
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:configuration.isPressed)
    }
}

@MainActor private struct ProjectFolder: View {
    static let size = CGSize(width:202,height:137)
    let project: ProjectFolderData
    let assets: [GenerationAsset]
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ReducedMotion private var reduceMotion
    @State private var hovered = false
    @State private var pointer = UnitPoint.center
    @State private var frames = [URL:CGImage]()

    private var dark: Bool { appearance == .dark }
    private var opening: Bool { hovered && !reduceMotion }
    private let front = ProjectFolderSilhouette(front:true)
    private let back = ProjectFolderSilhouette(front:false)

    var body: some View {
        ZStack {
            Ellipse().fill(.black.opacity(dark ? 0.57 : 0.23)).blur(radius:8)
                .frame(width:171,height:13).offset(y:64)
            back.fill(LinearGradient(colors:[Color.ink.opacity(dark ? 0.20 : 0.45),.signal.opacity(dark ? 0.42 : 0.64),.sunken],
                                     startPoint:.bottomLeading,endPoint:.topTrailing))
                .overlay {
                    if let asset = assets.first, let image = frames[asset.file] {
                        Image(decorative:image,scale:1).resizable().scaledToFill()
                            .frame(width:Self.size.width,height:Self.size.height).clipped()
                            .blur(radius:13).opacity(dark ? 0.42 : 0.55).clipShape(back)
                    }
                }
                .overlay {
                    back.stroke(LinearGradient(colors:[.white.opacity(0.68),.white.opacity(0.17),.black.opacity(0.28)],
                                               startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1)
                }
                .shadow(color:.black.opacity(0.2),radius:4,x:0,y:2)
            coverStack
            ZStack {
                front.fill(LinearGradient(colors:[Color.raised.opacity(0.88),.sunken,.raised],
                                            startPoint:.topLeading,endPoint:.bottomTrailing))
                if !reduceTransparency {
                    coverStack.compositingGroup().blur(radius:7).saturation(1.2)
                        .opacity(dark ? 0.68 : 0.74).clipShape(front)
                    front.fill(LinearGradient(stops:[
                        .init(color:.raised.opacity(0.14),location:0.35),
                        .init(color:.raised.opacity(dark ? 0.55 : 0.57),location:0.61),
                        .init(color:.raised.opacity(0.97),location:1)
                    ],startPoint:.top,endPoint:.bottom))
                    front.fill(RadialGradient(colors:[.white.opacity(dark ? 0.22 : 0.55),.clear],
                                              center:UnitPoint(x:0.27 + (pointer.x - 0.5) * 0.37,y:0.50),
                                              startRadius:0,endRadius:112))
                }
                front.stroke(LinearGradient(colors:[.white.opacity(dark ? 0.42 : 0.92),
                                                      .white.opacity(dark ? 0.13 : 0.58),.black.opacity(0.20)],
                                             startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1)
                Text(project.name).font(.system(size:14,weight:.semibold)).lineLimit(1).foregroundStyle(.ink)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomLeading)
                    .padding(.leading,19).padding(.trailing,44).padding(.bottom,17)
            }
            .shadow(color:.black.opacity(dark ? 0.52 : 0.17),radius:5,x:0,y:3)
            .rotation3DEffect(.degrees(opening ? -17 : -3),axis:(x:1,y:0,z:0),anchor:.bottom,perspective:0.65)
        }
        .frame(width:Self.size.width,height:Self.size.height)
        .rotation3DEffect(.degrees(opening ? (pointer.x - 0.5) * 8 : 0),axis:(x:0,y:1,z:0),perspective:0.55)
        .rotation3DEffect(.degrees(opening ? (0.5 - pointer.y) * 6 : 0),axis:(x:1,y:0,z:0),perspective:0.55)
        .offset(y:opening ? -4 : 0)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                hovered = true
                if !reduceMotion {
                    pointer = UnitPoint(x:min(1,max(0,location.x / Self.size.width)),
                                        y:min(1,max(0,location.y / Self.size.height)))
                }
            case .ended:
                hovered = false
                pointer = .center
            }
        }
        .animation(reduceMotion ? KeyPortMotion.fade : KeyPortMotion.panel,value:hovered)
        .animation(reduceMotion ? nil : KeyPortMotion.lift,value:pointer)
        .task(id:assets.map(\.file)) {
            var loaded = [URL:CGImage]()
            for asset in assets {
                guard !Task.isCancelled else { return }
                if let frame = await GenerationFrame.load(asset) { loaded[asset.file] = frame }
                if !Task.isCancelled { frames = loaded }
            }
            if assets.isEmpty { frames = [:] }
        }
        .accessibilityHidden(true)
    }

    private var coverStack: some View {
        ZStack {
            ForEach(Array(assets.reversed().enumerated()),id:\.element.file) { index, asset in
                let depth = assets.count - index - 1
                if let image = frames[asset.file] {
                    let edge = RoundedRectangle(cornerRadius:9,style:.continuous)
                    Color.sunken
                        .overlay { Image(decorative:image,scale:1).resizable().scaledToFill() }
                        .frame(width:153,height:88)
                        .clipShape(edge)
                        .overlay { edge.strokeBorder(.white.opacity(dark ? 0.28 : 0.62)) }
                        .shadow(color:.black.opacity(0.28),radius:4,x:0,y:2)
                        .rotationEffect(.degrees(opening ? Double(2-depth) * 4 - 4 : Double(2-depth) * 1.7 - 2.5))
                        .offset(x:CGFloat(depth-1) * (opening ? 12 : 7),
                                y:CGFloat(-7 - depth * 6) - (opening ? CGFloat(12 + depth * 2) : 0))
                }
            }
        }
        .frame(width:Self.size.width,height:Self.size.height)
    }
}
