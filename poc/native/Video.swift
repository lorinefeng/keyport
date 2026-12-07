import AVFoundation

func downloadRecoveredVideo(_ url: String,_ secret: String,_ root: URL,_ progress: ((Object) -> Void)?) throws -> Object {
    try retrieveMedia(url:url,method:"GET",body:nil,contentType:nil,endpoint:nil,header:nil,secret:secret,
                      mediaType:"video/mp4",root:root,limit:nil,progress:progress,validate:inspectRecoveredVideo)
}

func inspectRecoveredVideo(_ staging: URL) throws -> Object {
    let options = [AVURLAssetReferenceRestrictionsKey:AVAssetReferenceRestrictions.forbidAll.rawValue]
    let asset = AVURLAsset(url:staging,options:options)
    guard let track = asset.tracks(withMediaType:.video).first else { throw Failure("产物缺少视频轨道") }
    let size = track.naturalSize
    let duration = CMTimeGetSeconds(track.timeRange.duration)
    try require(duration.isFinite && duration > 0 && duration <= 15 &&
                size.width > 0 && size.width <= 4096 && size.height > 0 && size.height <= 4096,
                "产物的视频尺寸或时长超出当前操作范围")
    let reader = try AVAssetReader(asset:asset)
    let output = AVAssetReaderTrackOutput(track:track,outputSettings:[
        kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ])
    output.alwaysCopiesSampleData = false
    try require(reader.canAdd(output),"无法读取视频轨道")
    reader.add(output)
    try require(reader.startReading(),"无法开始视频解码")
    var frames = 0
    while let sample = output.copyNextSampleBuffer() {
        guard CMSampleBufferGetImageBuffer(sample) != nil, frames < 1800 else {
            reader.cancelReading()
            throw Failure("视频帧无效或超出当前操作范围")
        }
        frames += 1
    }
    try require(reader.status == .completed && frames > 0,"视频未能完整解码")
    return ["width":Int(size.width),"height":Int(size.height),"seconds":duration,"decodedFrames":frames]
}
