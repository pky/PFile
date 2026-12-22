@testable import PFile
import CoreFoundation
import CoreGraphics
import CoreVideo
import Metal
import Testing

@MainActor
struct StereoParallaxDirectionTests {
    @Test("手前と奥の帯が左右の目で期待する方向にずれ、視差が片目幅の2%未満になる")
    func render_displacesBandInExpectedDirection() throws {
        try #require(MTLCreateSystemDefaultDevice() != nil, "視差の検証には Metal デバイスが必要")

        let eyeWidth = 960
        let eyeHeight = 16
        let band = 468..<492
        let originalCenter = Double(band.lowerBound + band.upperBound - 1) / 2
        let maximumShift = Double(eyeWidth) * 0.02
        let renderer = try StereoFrameRenderer(
            size: CGSize(width: eyeWidth, height: eyeHeight),
            cleanAperture: nil, transform: .identity, pixelAspectRatio: 1
        )
        let source = try makeBuffer(width: eyeWidth, height: eyeHeight)
        let output = try makeBuffer(width: eyeWidth * 2, height: eyeHeight)
        try withPixels(in: source, flags: []) { pixels, bytesPerRow in
            for y in 0..<eyeHeight {
                let row = pixels.advanced(by: y * bytesPerRow)
                for x in 0..<eyeWidth {
                    row[x * 4] = 0
                    row[x * 4 + 1] = 0
                    row[x * 4 + 2] = band.contains(x) ? 255 : 0
                    row[x * 4 + 3] = 255
                }
            }
        }

        for (bandDepth, distance, leftDirection) in [(Float(1), "手前", 1.0), (Float(0), "奥", -1.0)] {
            let depth = StereoDepthEstimator.Map(width: eyeWidth, height: eyeHeight) { x, _ in
                band.contains(x) ? bandDepth : 0
            }
            try renderer.render(source, depth: depth, to: output)

            for (offset, eye, direction) in [(0, "左目", leftDirection), (eyeWidth, "右目", -leftDirection)] {
                let centers = try bandCenters(in: output, eyeOffset: offset, eyeWidth: eyeWidth)
                let shifts = centers.map { $0 - originalCenter }
                #expect(shifts.allSatisfy { $0 * direction >= 1 },
                        "\(distance)・\(eye)は期待する方向に1ピクセル以上ずれる。実測値 \(shifts)")
                #expect(shifts.allSatisfy { abs($0) < maximumShift },
                        "\(distance)・\(eye)のずれは片目幅の2%未満。実測値 \(shifts)")
            }
        }
    }

    private func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            StereoFrameRenderer.bufferAttributes() as CFDictionary, &buffer
        )
        try #require(status == kCVReturnSuccess)
        return try #require(buffer)
    }

    private func bandCenters(in buffer: CVPixelBuffer, eyeOffset: Int, eyeWidth: Int) throws -> [Double] {
        try withPixels(in: buffer, flags: .readOnly) { pixels, bytesPerRow in
            try (0..<CVPixelBufferGetHeight(buffer)).map { y in
                let row = pixels.advanced(by: y * bytesPerRow + eyeOffset * 4)
                var totalRed = 0.0
                var weightedX = 0.0
                // 線形補間で赤が混ざった画素も、赤成分に比例して重心に含める。
                for x in 0..<eyeWidth {
                    let red = Double(row[x * 4 + 2])
                    totalRed += red
                    weightedX += Double(x) * red
                }
                try #require(totalRed > 0, "出力の行 \(y) に赤い帯が必要")
                return weightedX / totalRed
            }
        }
    }

    private func withPixels<Result>(
        in buffer: CVPixelBuffer, flags: CVPixelBufferLockFlags,
        _ body: (UnsafeMutablePointer<UInt8>, Int) throws -> Result
    ) throws -> Result {
        try #require(CVPixelBufferLockBaseAddress(buffer, flags) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        let address = try #require(CVPixelBufferGetBaseAddress(buffer))
        return try body(address.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(buffer))
    }
}
