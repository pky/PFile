import Accelerate
import CoreML
import CoreVideo
import Vision

final class StereoDepthEstimator {
    struct Map {
        let width: Int
        let height: Int
        var values: [Float]

        init(width: Int, height: Int, valueAt: (Int, Int) -> Float) {
            self.width = width
            self.height = height
            self.values = .init(unsafeUninitializedCapacity: width * height) { buffer, count in
                for y in 0..<height {
                    for x in 0..<width {
                        buffer[y * width + x] = valueAt(x, y)
                    }
                }
                count = width * height
            }
        }
    }

    private let request: VNCoreMLRequest
    private var previous: Map?

    static var modelURL: URL? {
        Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc")
    }

    init() throws {
        guard let url = Self.modelURL else {
            throw Stereo3DConversionError.modelUnavailable
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let model = try MLModel(contentsOf: url, configuration: configuration)
        request = VNCoreMLRequest(model: try VNCoreMLModel(for: model))
        request.imageCropAndScaleOption = .scaleFill
    }

    func resetSmoothing() {
        previous = nil
    }

    func estimate(_ image: CVPixelBuffer) throws -> Map {
        try VNImageRequestHandler(cvPixelBuffer: image, options: [:]).perform([request])
        for result in request.results ?? [] {
            let map: Map?
            if let image = result as? VNPixelBufferObservation {
                map = Self.read(image.pixelBuffer)
            } else if let array = (result as? VNCoreMLFeatureValueObservation)?.featureValue.multiArrayValue {
                map = Self.read(array)
            } else {
                continue
            }
            if let map { return normalize(map) }
        }
        throw StereoVideoProcessingError.invalidDepth
    }

    private func normalize(_ map: Map) -> Map {
        var map = map
        var minimum = Float.infinity
        var maximum = -Float.infinity
        for depth in map.values where depth.isFinite {
            minimum = min(minimum, depth)
            maximum = max(maximum, depth)
        }

        let range = maximum - minimum
        let prior = previous.flatMap { prior in
            prior.width == map.width && prior.height == map.height ? prior.values : nil
        }
        for index in map.values.indices {
            let depth = map.values[index]
            let normalized = depth.isFinite && range.isFinite && range > 0 ? (depth - minimum) / range : 0.5
            // 物が動いて奥行きが大きく変わった画素は平均せず、輪郭が前のフレームの位置に残らないようにする。
            map.values[index] = prior.map { abs(normalized - $0[index]) < 0.1 ? normalized * 0.6 + $0[index] * 0.4 : normalized }
                ?? normalized
        }
        previous = map
        return Self.widenNear(map)
    }

    /// 奥行きの境目を手前の側へ横に広げ、輪郭の色の画素が手前の物と一緒に動くようにする。
    private static func widenNear(_ map: Map) -> Map {
        var widened = map
        var source = map.values
        source.withUnsafeMutableBytes { input in
            widened.values.withUnsafeMutableBytes { output in
                let rowBytes = map.width * MemoryLayout<Float>.stride
                var inputBuffer = vImage_Buffer(
                    data: input.baseAddress, height: vImagePixelCount(map.height),
                    width: vImagePixelCount(map.width), rowBytes: rowBytes
                )
                var outputBuffer = vImage_Buffer(
                    data: output.baseAddress, height: vImagePixelCount(map.height),
                    width: vImagePixelCount(map.width), rowBytes: rowBytes
                )
                _ = vImageMax_PlanarF(&inputBuffer, &outputBuffer, nil, 0, 0, 1, 5, vImage_Flags(kvImageNoFlags))
            }
        }
        return widened
    }

    private static func read(_ buffer: CVPixelBuffer) -> Map? {
        let flags = CVPixelBufferLockFlags.readOnly
        guard CVPixelBufferLockBaseAddress(buffer, flags) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }

        guard let address = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_OneComponent32Float, kCVPixelFormatType_DepthFloat32,
             kCVPixelFormatType_DisparityFloat32:
            return Map(width: width, height: height) { x, y in
                address.load(fromByteOffset: y * rowBytes + x * MemoryLayout<Float>.stride, as: Float.self)
            }
        case kCVPixelFormatType_OneComponent16Half, kCVPixelFormatType_DepthFloat16,
             kCVPixelFormatType_DisparityFloat16:
            return Map(width: width, height: height) { x, y in
                Float(address.load(fromByteOffset: y * rowBytes + x * MemoryLayout<Float16>.stride, as: Float16.self))
            }
        case kCVPixelFormatType_OneComponent8, kCVPixelFormatType_32BGRA:
            let pixelBytes = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA ? 4 : 1
            return Map(width: width, height: height) { x, y in
                Float(address.load(fromByteOffset: y * rowBytes + x * pixelBytes, as: UInt8.self))
            }
        default:
            return nil
        }
    }

    private static func read(_ array: MLMultiArray) -> Map? {
        let shape = array.shape.map(\.intValue)
        let nonSingletonAxes = shape.indices.filter { shape[$0] > 1 }
        guard shape.count >= 2, nonSingletonAxes.count <= 2 else { return nil }
        let axes = nonSingletonAxes.count == 2 ? nonSingletonAxes : Array(shape.indices.suffix(2))
        let height = shape[axes[0]]
        let width = shape[axes[1]]
        let strides = array.strides.map(\.intValue)
        let rowStride = strides[axes[0]]
        let columnStride = strides[axes[1]]
        guard width > 0, height > 0 else { return nil }

        func readValues<T: BinaryFloatingPoint>(_ type: T.Type) -> Map {
            array.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: type)
                return Map(width: width, height: height) { x, y in
                    Float(values[y * rowStride + x * columnStride])
                }
            }
        }

        switch array.dataType {
        case .float16: return readValues(Float16.self)
        case .float32: return readValues(Float.self)
        case .double: return readValues(Double.self)
        case .int32:
            return array.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Int32.self)
                return Map(width: width, height: height) { x, y in
                    Float(values[y * rowStride + x * columnStride])
                }
            }
        default: return nil
        }
    }
}
