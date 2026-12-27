#if !targetEnvironment(simulator)
import AVFoundation
import MetalKit
import OSLog
import QuartzCore

private struct Stereo3DDepthSample: @unchecked Sendable {
    // アップロード完了後は GPU からの読み取り専用にする。
    let texture: any MTLTexture
    let milliseconds: Double
}

/// モデルと奥行きテクスチャの生成は、このキューに閉じ込める。
private final class Stereo3DDepthWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "jp.pky.pfile.stereo3d-depth", qos: .userInitiated)
    private var estimator: StereoDepthEstimator?

    func load() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                continuation.resume(with: Result { self.estimator = try StereoDepthEstimator() })
            }
        }
    }

    func resetSmoothing() {
        queue.async { self.estimator?.resetSmoothing() }
    }

    func estimate(
        _ buffer: CVPixelBuffer,
        device: any MTLDevice,
        completion: @escaping @Sendable (Result<Stereo3DDepthSample, Error>) -> Void
    ) -> DispatchWorkItem {
        let work = DispatchWorkItem {
            completion(Result {
                let started = CACurrentMediaTime()
                guard let estimator = self.estimator else {
                    throw Stereo3DConversionError.modelUnavailable
                }
                let depth = try estimator.estimate(buffer)
                let milliseconds = (CACurrentMediaTime() - started) * 1_000
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .r16Float, width: depth.width, height: depth.height, mipmapped: false
                )
                descriptor.storageMode = .shared
                descriptor.usage = .shaderRead
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw StereoVideoProcessingError.metalUnavailable
                }
                let values = depth.values.map { Float16($0) }
                values.withUnsafeBytes { bytes in
                    texture.replace(
                        region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                        withBytes: bytes.baseAddress!, bytesPerRow: depth.width * MemoryLayout<Float16>.stride
                    )
                }
                return Stereo3DDepthSample(texture: texture, milliseconds: milliseconds)
            })
        }
        queue.async(execute: work)
        return work
    }
}

@MainActor
final class Stereo3DRealtimeRenderer: NSObject, MTKViewDelegate {
    nonisolated static func sourceSize(format: CMFormatDescription?, fallback: CGSize) -> CGSize {
        guard let format else { return fallback }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        guard dimensions.width > 0, dimensions.height > 0 else { return fallback }
        return CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
    }

    nonisolated static func outputSize(for size: CGSize) -> (width: Int, height: Int) {
        let scale = min(1, 1920 / max(size.width, size.height))
        return (max(2, Int((size.width * scale / 2).rounded()) * 2),
                max(2, Int((size.height * scale / 2).rounded()) * 2))
    }

    private struct Geometry {
        let sourceWidth: Int
        let sourceHeight: Int
        let eyeWidth: Int
        let eyeHeight: Int
        var sourceX: SIMD4<Float>
        var sourceY: SIMD4<Float>

        init(buffer: CVPixelBuffer, transform: CGAffineTransform, format: CMFormatDescription?) throws {
            sourceWidth = CVPixelBufferGetWidth(buffer)
            sourceHeight = CVPixelBufferGetHeight(buffer)
            // 縮小後も元の座標で切り抜きと平行移動を計算し、最後に入力のUVへ正規化する。
            let size = Stereo3DRealtimeRenderer.sourceSize(
                format: format, fallback: CGSize(width: sourceWidth, height: sourceHeight)
            )
            var aperture = CGRect(origin: .zero, size: size)
            var pixelAspectRatio: CGFloat = 1

            if let format {
                let clean = CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true)
                if !clean.isEmpty, aperture.contains(clean) {
                    aperture = clean
                    let display = CMVideoFormatDescriptionGetPresentationDimensions(
                        format, usePixelAspectRatio: true, useCleanAperture: true
                    )
                    let ratio = display.width / clean.width
                    if ratio.isFinite, ratio > 0 { pixelAspectRatio = ratio }
                }
            }
            let corrected = CGAffineTransform(scaleX: pixelAspectRatio, y: 1).concatenating(transform)
            let upright = aperture.applying(corrected)
            guard upright.width.isFinite, upright.height.isFinite, upright.width > 0, upright.height > 0,
                  corrected.a * corrected.d != corrected.b * corrected.c else {
                throw Stereo3DConversionError.unsupportedFormat
            }
            (eyeWidth, eyeHeight) = Stereo3DRealtimeRenderer.outputSize(for: upright.size)

            let inverse = corrected.inverted()
            let origin = upright.origin.applying(inverse)
            sourceX = SIMD4(
                Float(inverse.a * upright.width / size.width),
                Float(inverse.c * upright.height / size.width),
                Float(origin.x / size.width), 0
            )
            sourceY = SIMD4(
                Float(inverse.b * upright.width / size.height),
                Float(inverse.d * upright.height / size.height),
                Float(origin.y / size.height), 0
            )
        }

        var mapsEntireBuffer: Bool {
            sourceX == SIMD4(1, 0, 0, 0) && sourceY == SIMD4(0, 1, 0, 0)
                && sourceWidth == eyeWidth && sourceHeight == eyeHeight
        }
    }

    private struct FrameCounts {
        var display = 0
        var video = 0
        var depth = 0
        var depthMilliseconds = 0.0
    }

    let device: any MTLDevice
    private var videoOutput: AVPlayerItemVideoOutput
    private let queue: any MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let orientPipeline: any MTLComputePipelineState
    private let stereoPipeline: any MTLComputePipelineState
    private let presentPipeline: any MTLComputePipelineState
    private let depthWorker = Stereo3DDepthWorker()
    private let depthBuffer: CVPixelBuffer
    private let depthBufferBacking: CVMetalTexture
    private let depthInput: any MTLTexture
    private let neutralDepth: any MTLTexture

    private weak var view: MTKView?
    private var trackTransform: CGAffineTransform?
    private var format: CMFormatDescription?
    private var geometry: Geometry?
    private var uprightTexture: (any MTLTexture)?
    private var stereoTexture: (any MTLTexture)?
    private var latestFrame: CVPixelBuffer?
    private var latestDepth: (any MTLTexture)?
    private var depthGeneration = UUID()
    private var depthWork: DispatchWorkItem?
    private var depthInFlight = false
    // CVMetalTexture とデコード済みの入力は GPU コマンド完了まで保持する。
    private var renderInputs: (buffer: CVPixelBuffer?, backing: CVMetalTexture?)?
    private var needsPresentation = false
    private var needsDepthPresentation = false
    private var didDrawFrame = false
    private var stopped = false

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "jp.pky.pfile", category: "stereo3d.playback"
    )
    private var startedAt: CFTimeInterval?
    private var measurementTask: Task<Void, Never>?
    private var counts = FrameCounts()

    /// 左右の映像を内側へ寄せる量（片目幅に対する割合）。変えたら一時停止中でも描き直す。
    var eyeShift: Float = 0.139 {
        didSet { needsPresentation = true }
    }

    var zoom: Float = 1 {
        didSet { needsPresentation = true }
    }

    var canReadFrames: (() -> Bool)?
    var isPlaybackPaused: (() -> Bool)?
    var onDrawableAttached: (() -> Void)?
    var onFirstFrame: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(videoOutput: AVPlayerItemVideoOutput) throws {
        self.videoOutput = videoOutput
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let orient = library.makeFunction(name: "stereo3DOrient"),
              let stereo = library.makeFunction(name: "stereo3DSynthesize"),
              let present = library.makeFunction(name: "stereo3DPresent") else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        self.device = device
        self.queue = queue
        orientPipeline = try device.makeComputePipelineState(function: orient)
        stereoPipeline = try device.makeComputePipelineState(function: stereo)
        presentPipeline = try device.makeComputePipelineState(function: present)

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        textureCache = cache

        // モデル入力用に正立フレームを縮小し、動画の解像度に依存しないサイズで Vision に渡す。
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            nil, 518, 518, kCVPixelFormatType_32BGRA,
            StereoFrameRenderer.bufferAttributes() as CFDictionary, &buffer
        ) == kCVReturnSuccess, let buffer else {
            throw StereoVideoProcessingError.pixelBufferUnavailable
        }
        depthBuffer = buffer
        let input = try Self.texture(for: buffer, cache: cache, usage: .shaderWrite)
        depthBufferBacking = input.backing
        depthInput = input.texture

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let neutral = device.makeTexture(descriptor: descriptor) else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        var value = Float16(0.5)
        neutral.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                        withBytes: &value, bytesPerRow: MemoryLayout<Float16>.stride)
        neutralDepth = neutral
        super.init()
    }

    func loadModel() async throws {
        try await depthWorker.load()
    }

    func configure(videoOutput: AVPlayerItemVideoOutput, transform: CGAffineTransform, format: CMFormatDescription?) {
        self.videoOutput = videoOutput
        trackTransform = transform
        self.format = format
    }

    func attach(to view: MTKView) {
        guard !stopped else { return }
        self.view = view
        view.delegate = self
        view.isPaused = false
        onDrawableAttached?()
    }

    func stop() {
        stopped = true
        setMeasuring(false)
        view?.isPaused = true
        view?.delegate = nil
        depthWork?.cancel()
        depthWork = nil
        invalidateDepth()
    }

    func invalidateDepth() {
        depthGeneration = UUID()
        latestFrame = nil
        latestDepth = nil
        needsDepthPresentation = false
        depthWorker.resetSmoothing()
    }

    func setMeasuring(_ enabled: Bool) {
        guard enabled, !stopped else {
            measurementTask?.cancel()
            measurementTask = nil
            counts = FrameCounts()
            return
        }
        guard measurementTask == nil else { return }
        startedAt = startedAt ?? CACurrentMediaTime()
        counts = FrameCounts()
        measurementTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.logMeasurement()
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsPresentation = true
    }

    func draw(in view: MTKView) {
        guard !stopped, renderInputs == nil, let trackTransform else { return }
        let time = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
        let canRead = canReadFrames?() != false
        let hasFrame = time.isValid && canRead && videoOutput.hasNewPixelBuffer(forItemTime: time)
        // 一時停止中のシーク先にも、推定が終わり次第、奥行きを反映する。
        let paused = canRead && isPlaybackPaused?() == true
        let needsPausedEstimate = paused && latestFrame != nil && latestDepth == nil && !depthInFlight
        let redrawDepth = paused && (needsDepthPresentation || needsPausedEstimate)
        guard hasFrame || redrawDepth || (needsPresentation && latestFrame != nil),
              let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return }
        let newFrame = hasFrame ? videoOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) : nil
        let buffer = newFrame ?? (redrawDepth ? latestFrame : nil)
        guard buffer != nil || latestFrame != nil else { return }

        do {
            var sourceBacking: CVMetalTexture?
            var generation: UUID?
            if let buffer {
                if newFrame != nil, measurementTask != nil { counts.video += 1 }
                let source = try Self.texture(for: buffer, cache: textureCache, usage: .shaderRead)
                sourceBacking = source.backing
                let geometry = try prepareTextures(for: buffer, transform: trackTransform)
                latestFrame = buffer
                needsDepthPresentation = false
                if let uprightTexture {
                    try encodeOrientation(command, source: source.texture, output: uprightTexture, geometry: geometry)
                }
                if !depthInFlight, newFrame != nil || needsPausedEstimate {
                    try encodeOrientation(command, source: source.texture, output: depthInput, geometry: geometry)
                    generation = depthGeneration
                }
                if let stereoTexture {
                    try encode(stereoPipeline, on: command, output: stereoTexture) { encoder in
                        encoder.setTexture(uprightTexture ?? source.texture, index: 0)
                        encoder.setTexture(latestDepth ?? neutralDepth, index: 1)
                        encoder.setTexture(stereoTexture, index: 2)
                    }
                }
            }
            guard let stereoTexture else { return }
            var eyeShift = eyeShift
            var zoom = zoom
            try encode(presentPipeline, on: command, output: drawable.texture) { encoder in
                encoder.setTexture(stereoTexture, index: 0)
                encoder.setTexture(drawable.texture, index: 1)
                encoder.setBytes(&eyeShift, length: MemoryLayout.size(ofValue: eyeShift), index: 0)
                encoder.setBytes(&zoom, length: MemoryLayout.size(ofValue: zoom), index: 1)
            }
            renderInputs = (buffer, sourceBacking)
            if generation != nil { depthInFlight = true }
            needsPresentation = false
            command.present(drawable)
            let depthTicket = generation
            command.addCompletedHandler { command in
                let succeeded = command.status == .completed
                DispatchQueue.main.async {
                    self.finishRender(succeeded: succeeded, depthTicket: depthTicket)
                }
            }
            command.commit()
        } catch {
            onFailure?("映像フレームを表示できませんでした")
        }
    }

    private func finishRender(succeeded: Bool, depthTicket: UUID?) {
        renderInputs = nil
        guard !stopped else { return }
        guard succeeded else {
            onFailure?("映像フレームを表示できませんでした")
            return
        }
        if measurementTask != nil { counts.display += 1 }
        if let depthTicket {
            if depthTicket == depthGeneration {
                startDepthEstimate(generation: depthTicket)
            } else {
                depthInFlight = false
            }
        }
        if !didDrawFrame {
            didDrawFrame = true
            onFirstFrame?()
        }
    }

    private func startDepthEstimate(generation: UUID) {
        depthWork = depthWorker.estimate(depthBuffer, device: device) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.depthWork = nil
                self.depthInFlight = false
                guard generation == self.depthGeneration else { return }
                switch result {
                case let .success(sample):
                    self.latestDepth = sample.texture
                    self.needsDepthPresentation = true
                    if self.measurementTask != nil {
                        self.counts.depth += 1
                        self.counts.depthMilliseconds += sample.milliseconds
                    }
                case .failure:
                    self.onFailure?("奥行きを推定できませんでした")
                }
            }
        }
    }

    private func prepareTextures(for buffer: CVPixelBuffer, transform: CGAffineTransform) throws -> Geometry {
        if let geometry, geometry.sourceWidth == CVPixelBufferGetWidth(buffer),
           geometry.sourceHeight == CVPixelBufferGetHeight(buffer) { return geometry }

        let geometry = try Geometry(buffer: buffer, transform: transform, format: format)
        let stereo = try makeFrameTexture(width: geometry.eyeWidth * 2, height: geometry.eyeHeight)
        uprightTexture = geometry.mapsEntireBuffer
            ? nil : try makeFrameTexture(width: geometry.eyeWidth, height: geometry.eyeHeight)
        stereoTexture = stereo
        self.geometry = geometry
        invalidateDepth()
        return geometry
    }

    private func makeFrameTexture(width: Int, height: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        return texture
    }

    private static func texture(for buffer: CVPixelBuffer, cache: CVMetalTextureCache, usage: MTLTextureUsage)
        throws -> (backing: CVMetalTexture, texture: any MTLTexture) {
        var backing: CVMetalTexture?
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, attributes, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &backing
        ) == kCVReturnSuccess, let backing, let texture = CVMetalTextureGetTexture(backing) else {
            throw StereoVideoProcessingError.pixelBufferUnavailable
        }
        return (backing, texture)
    }

    private func encodeOrientation(
        _ command: any MTLCommandBuffer, source: any MTLTexture, output: any MTLTexture, geometry: Geometry
    ) throws {
        var x = geometry.sourceX
        var y = geometry.sourceY
        try encode(orientPipeline, on: command, output: output) { encoder in
            encoder.setTexture(source, index: 0)
            encoder.setTexture(output, index: 1)
            encoder.setBytes(&x, length: MemoryLayout.size(ofValue: x), index: 0)
            encoder.setBytes(&y, length: MemoryLayout.size(ofValue: y), index: 1)
        }
    }

    private func encode(
        _ pipeline: any MTLComputePipelineState, on command: any MTLCommandBuffer, output: any MTLTexture,
        configure: (any MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let encoder = command.makeComputeCommandEncoder() else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: output.width, height: output.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: min(8, pipeline.maxTotalThreadsPerThreadgroup / width), depth: 1)
        )
        encoder.endEncoding()
    }

    private func logMeasurement() {
        guard let startedAt else { return }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let line = String(
            format: "[Stereo3DPlayer] elapsed=%.1f displayFPS=%.1f videoFPS=%.1f depthFPS=%.1f depthMs=%.1f thermal=%@",
            locale: Locale(identifier: "en_US_POSIX"),
            CACurrentMediaTime() - startedAt, Double(counts.display) / 10, Double(counts.video) / 10,
            Double(counts.depth) / 10, counts.depthMilliseconds / Double(max(1, counts.depth)), thermal
        )
        counts = FrameCounts()
        print(line)
        Self.logger.notice("\(line, privacy: .public)")
    }
}
#endif
