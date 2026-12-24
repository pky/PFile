import CoreGraphics
import CoreVideo
import Metal

final class StereoFrameRenderer {
    let eyeWidth: Int
    let eyeHeight: Int

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let orientPipeline: any MTLComputePipelineState
    private let stereoPipeline: any MTLComputePipelineState
    private let sourceSize: CGSize
    private let transform: CGAffineTransform
    private let uprightBounds: CGRect
    private var uprightBuffer: CVPixelBuffer?
    private var depthTexture: (any MTLTexture)?

    init(size: CGSize, cleanAperture: CGRect?, transform preferredTransform: CGAffineTransform, pixelAspectRatio: CGFloat) throws {
        let transform = CGAffineTransform(scaleX: pixelAspectRatio, y: 1).concatenating(preferredTransform)
        let bounds = (cleanAperture ?? CGRect(origin: .zero, size: size)).applying(transform)
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0,
              transform.a * transform.d != transform.b * transform.c else {
            throw Stereo3DConversionError.unsupportedFormat
        }
        let scale = min(1, 1920 / bounds.width)
        eyeWidth = Self.evenDimension(bounds.width * scale)
        eyeHeight = Self.evenDimension(bounds.height * scale)
        sourceSize = size
        self.transform = transform
        uprightBounds = bounds

        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let orient = library.makeFunction(name: "stereo3DOrient"),
              let stereo = library.makeFunction(name: "stereo3DSynthesize") else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        self.device = device
        self.queue = queue
        orientPipeline = try device.makeComputePipelineState(function: orient)
        stereoPipeline = try device.makeComputePipelineState(function: stereo)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        textureCache = cache
    }

    static func bufferAttributes(width: Int? = nil, height: Int? = nil) -> [String: Any] {
        var attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        attributes[kCVPixelBufferWidthKey as String] = width
        attributes[kCVPixelBufferHeightKey as String] = height
        return attributes
    }

    func upright(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        if transform.isIdentity, uprightBounds == CGRect(origin: .zero, size: sourceSize),
           CVPixelBufferGetWidth(source) == eyeWidth,
           CVPixelBufferGetHeight(source) == eyeHeight {
            return source
        }

        let destination: CVPixelBuffer
        if let uprightBuffer {
            destination = uprightBuffer
        } else {
            var buffer: CVPixelBuffer?
            let attributes = Self.bufferAttributes() as CFDictionary
            guard CVPixelBufferCreate(nil, eyeWidth, eyeHeight, kCVPixelFormatType_32BGRA, attributes, &buffer)
                    == kCVReturnSuccess, let buffer else {
                throw StereoVideoProcessingError.pixelBufferUnavailable
            }
            destination = buffer
            uprightBuffer = buffer
        }

        let input = try texture(for: source, usage: .shaderRead)
        let output = try texture(for: destination, usage: .shaderWrite)
        let inverse = transform.inverted()
        let origin = uprightBounds.origin.applying(inverse)
        var x = SIMD4<Float>(
            Float(inverse.a * uprightBounds.width / sourceSize.width),
            Float(inverse.c * uprightBounds.height / sourceSize.width),
            Float(origin.x / sourceSize.width), 0
        )
        var y = SIMD4<Float>(
            Float(inverse.b * uprightBounds.width / sourceSize.height),
            Float(inverse.d * uprightBounds.height / sourceSize.height),
            Float(origin.y / sourceSize.height), 0
        )
        try withExtendedLifetime((input.backing, output.backing)) {
            try dispatch(orientPipeline, output: output.texture) { encoder in
                encoder.setTexture(input.texture, index: 0)
                encoder.setTexture(output.texture, index: 1)
                encoder.setBytes(&x, length: MemoryLayout.size(ofValue: x), index: 0)
                encoder.setBytes(&y, length: MemoryLayout.size(ofValue: y), index: 1)
            }
        }
        return destination
    }

    func render(_ source: CVPixelBuffer, depth: StereoDepthEstimator.Map, to destination: CVPixelBuffer) throws {
        let input = try texture(for: source, usage: .shaderRead)
        let output = try texture(for: destination, usage: .shaderWrite)
        if depthTexture?.width != depth.width || depthTexture?.height != depth.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: depth.width, height: depth.height, mipmapped: false
            )
            descriptor.storageMode = .shared
            descriptor.usage = .shaderRead
            depthTexture = device.makeTexture(descriptor: descriptor)
        }
        guard let depthTexture else { throw StereoVideoProcessingError.metalUnavailable }
        let halfValues = depth.values.map { Float16($0) }
        halfValues.withUnsafeBytes { bytes in
            depthTexture.replace(
                region: MTLRegionMake2D(0, 0, depth.width, depth.height), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: depth.width * MemoryLayout<Float16>.stride
            )
        }

        try withExtendedLifetime((input.backing, output.backing)) {
            try dispatch(stereoPipeline, output: output.texture) { encoder in
                encoder.setTexture(input.texture, index: 0)
                encoder.setTexture(depthTexture, index: 1)
                encoder.setTexture(output.texture, index: 2)
            }
        }
    }

    private static func evenDimension(_ dimension: CGFloat) -> Int {
        max(2, Int((dimension / 2).rounded()) * 2)
    }

    private func texture(for buffer: CVPixelBuffer, usage: MTLTextureUsage) throws
        -> (backing: CVMetalTexture, texture: any MTLTexture) {
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        var backing: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(
            nil, textureCache, buffer, attributes, .bgra8Unorm,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &backing
        ) == kCVReturnSuccess, let backing, let texture = CVMetalTextureGetTexture(backing) else {
            throw StereoVideoProcessingError.pixelBufferUnavailable
        }
        return (backing, texture)
    }

    private func dispatch(
        _ pipeline: any MTLComputePipelineState,
        output: any MTLTexture,
        configure: (any MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw StereoVideoProcessingError.metalUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: output.width, height: output.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width, height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1)
        )
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw command.error ?? StereoVideoProcessingError.metalUnavailable
        }
    }
}
