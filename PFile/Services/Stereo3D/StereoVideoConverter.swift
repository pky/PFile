import AVFoundation
import CoreVideo

enum StereoVideoProcessingError: LocalizedError {
    case invalidDepth
    case metalUnavailable
    case pixelBufferUnavailable
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidDepth: "奥行きを推定できませんでした"
        case .metalUnavailable: "立体映像の合成に失敗しました"
        case .pixelBufferUnavailable: "映像フレームを準備できませんでした"
        case .encodingFailed: "3D 動画を書き出せませんでした"
        }
    }
}

struct StereoVideoConverter: StereoVideoConverting {
    func convert(input: URL, output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: input)
        let videoTrack: AVAssetTrack
        let reader: AVAssetReader
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw Stereo3DConversionError.unsupportedFormat
            }
            videoTrack = track
            reader = try AVAssetReader(asset: asset)
        } catch {
            try Task.checkCancellation()
            throw Stereo3DConversionError.unsupportedFormat
        }

        let video = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: StereoFrameRenderer.bufferAttributes())
        video.alwaysCopiesSampleData = false
        guard reader.canAdd(video) else { throw Stereo3DConversionError.unsupportedFormat }
        reader.add(video)

        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let (size, transform, formats) = try await videoTrack.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let geometry = Self.sourceGeometry(naturalSize: size, format: formats.first)
        let duration = try await asset.load(.duration).seconds
        let channelCount: Int
        if let audioTrack,
           let format = try await audioTrack.load(.formatDescriptions).first,
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
            channelCount = min(max(Int(description.pointee.mChannelsPerFrame), 1), 2)
        } else {
            channelCount = 2
        }

        // 書き出し側の AAC と同じチャンネル数とサンプルレートで読み出し、5.1ch などはここでダウンミックスする。
        let audio = try audioTrack.map { track in
            let audio = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: channelCount,
                AVSampleRateKey: 48_000,
            ])
            audio.alwaysCopiesSampleData = false
            guard reader.canAdd(audio) else { throw Stereo3DConversionError.unsupportedFormat }
            reader.add(audio)
            return audio
        }

        try Task.checkCancellation()
        guard reader.startReading() else {
            try Task.checkCancellation()
            throw Stereo3DConversionError.unsupportedFormat
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        let estimator = try StereoDepthEstimator()
        let renderer = try StereoFrameRenderer(
            size: geometry.size, cleanAperture: geometry.cleanAperture,
            transform: transform, pixelAspectRatio: geometry.pixelAspectRatio
        )
        try Task.checkCancellation()
        let movie = try MovieWriter(
            output: output, renderer: renderer, audioChannels: audio == nil ? nil : channelCount
        )
        var saved = false
        defer {
            if !saved {
                if movie.writer.status == .writing { movie.writer.cancelWriting() }
                try? FileManager.default.removeItem(at: output)
            }
        }

        do {
            try await write(
                reader: reader, video: video, audio: audio, movie: movie,
                renderer: renderer, estimator: estimator, duration: duration, progress: progress
            )
            try Task.checkCancellation()
            await movie.writer.finishWriting()
            try Task.checkCancellation()
            guard movie.writer.status == .completed else {
                throw movie.writer.error ?? StereoVideoProcessingError.encodingFailed
            }
            saved = true
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    private static func sourceGeometry(
        naturalSize: CGSize, format: CMFormatDescription?
    ) -> (size: CGSize, cleanAperture: CGRect?, pixelAspectRatio: CGFloat) {
        guard let format,
              let ratio = CMFormatDescriptionGetExtension(
                format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio
              ) as? [String: NSNumber],
              let horizontal = ratio[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String]?.doubleValue,
              let vertical = ratio[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String]?.doubleValue,
              horizontal.isFinite, vertical.isFinite, horizontal > 0, vertical > 0, horizontal != vertical else {
            return (naturalSize, nil, 1)
        }

        let pixelAspectRatio = CGFloat(horizontal / vertical)
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard pixelAspectRatio.isFinite, pixelAspectRatio > 0, dimensions.width > 0, dimensions.height > 0 else {
            return (naturalSize, nil, 1)
        }
        // naturalSize は画素アスペクト比を反映している場合があるため、補正は符号化サイズに適用する。
        let size = CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        let encodedBounds = CGRect(origin: .zero, size: size)
        let aperture = CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true)
        return (size, !aperture.isEmpty && encodedBounds.contains(aperture) ? aperture : nil, pixelAspectRatio)
    }

    private func write(
        reader: AVAssetReader,
        video: AVAssetReaderTrackOutput,
        audio: AVAssetReaderTrackOutput?,
        movie: MovieWriter,
        renderer: StereoFrameRenderer,
        estimator: StereoDepthEstimator,
        duration: Double,
        progress: @Sendable (Double) -> Void
    ) async throws {
        var videoFinished = false
        var audioFinished = audio == nil
        var wroteVideo = false
        while !videoFinished || !audioFinished {
            try Task.checkCancellation()
            guard movie.writer.status == .writing else {
                throw movie.writer.error ?? StereoVideoProcessingError.encodingFailed
            }
            if reader.status == .failed {
                throw reader.error ?? Stereo3DConversionError.unsupportedFormat
            }

            var advanced = false
            if !videoFinished, movie.video.isReadyForMoreMediaData {
                videoFinished = try autoreleasepool {
                    guard let sample = video.copyNextSampleBuffer() else {
                        movie.video.markAsFinished()
                        return true
                    }
                    guard let input = CMSampleBufferGetImageBuffer(sample) else {
                        throw Stereo3DConversionError.unsupportedFormat
                    }
                    let upright = try renderer.upright(input)
                    let depth = try estimator.estimate(upright)
                    try Task.checkCancellation()
                    let destination = try movie.makeFrameBuffer()
                    try renderer.render(upright, depth: depth, to: destination)
                    try Task.checkCancellation()

                    let time = CMSampleBufferGetPresentationTimeStamp(sample)
                    try movie.appendFrame(destination, at: time, duration: CMSampleBufferGetDuration(sample))
                    wroteVideo = true
                    let fraction = time.seconds / duration
                    progress(fraction.isFinite ? min(max(fraction, 0), 1) : 0)
                    return false
                }
                advanced = true
            }
            if !audioFinished, let audio, let audioInput = movie.audio, audioInput.isReadyForMoreMediaData {
                audioFinished = try autoreleasepool {
                    guard let sample = audio.copyNextSampleBuffer() else {
                        audioInput.markAsFinished()
                        return true
                    }
                    guard audioInput.append(sample) else {
                        throw movie.writer.error ?? StereoVideoProcessingError.encodingFailed
                    }
                    return false
                }
                advanced = true
            }

            // 片方の入力が書き込み待ちでも、もう片方の入力は処理する。
            if !advanced { try await Task.sleep(for: .milliseconds(5)) }
        }
        guard reader.status != .failed else { throw reader.error ?? Stereo3DConversionError.unsupportedFormat }
        guard wroteVideo else { throw Stereo3DConversionError.unsupportedFormat }
    }
}

private struct MovieWriter {
    let writer: AVAssetWriter
    let video: AVAssetWriterInput
    let audio: AVAssetWriterInput?
    private let framePool: CVPixelBufferPool

    init(output: URL, renderer: StereoFrameRenderer, audioChannels: Int?) throws {
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw CocoaError(.fileWriteFileExists)
        }

        let width = renderer.eyeWidth * 2
        let height = renderer.eyeHeight
        let attributes = StereoFrameRenderer.bufferAttributes(width: width, height: height)
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
              let pool else {
            throw StereoVideoProcessingError.pixelBufferUnavailable
        }
        framePool = pool
        let audioSettings = audioChannels.map { channels -> [String: Any] in
            [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: 192_000,
            ]
        }

        var lastError: Error = StereoVideoProcessingError.encodingFailed
        for codec in [AVVideoCodecType.hevc, .h264] {
            try Task.checkCancellation()
            let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 4],
            ]
            guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else { continue }
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            guard writer.canAdd(video) else { continue }
            writer.add(video)
            var audio: AVAssetWriterInput?
            if let audioSettings {
                guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                    throw StereoVideoProcessingError.encodingFailed
                }
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                guard writer.canAdd(input) else { throw StereoVideoProcessingError.encodingFailed }
                writer.add(input)
                audio = input
            }

            guard writer.startWriting() else {
                lastError = writer.error ?? lastError
                try? FileManager.default.removeItem(at: output)
                continue
            }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer
            self.video = video
            self.audio = audio
            return
        }
        throw lastError
    }

    func makeFrameBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, framePool, &buffer) == kCVReturnSuccess,
              let buffer else {
            throw StereoVideoProcessingError.pixelBufferUnavailable
        }
        return buffer
    }

    func appendFrame(_ frame: CVPixelBuffer, at time: CMTime, duration: CMTime) throws {
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: frame, formatDescriptionOut: &description
        ) == noErr, let description else {
            throw StereoVideoProcessingError.encodingFailed
        }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: frame, formatDescription: description, sampleTiming: &timing,
            sampleBufferOut: &sample
        ) == noErr, let sample, video.append(sample) else {
            throw writer.error ?? StereoVideoProcessingError.encodingFailed
        }
    }
}
