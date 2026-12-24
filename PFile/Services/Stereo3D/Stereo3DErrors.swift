import Foundation

enum Stereo3DConversionError: Error, Equatable {
    case modelUnavailable
    case unsupportedFormat
}

enum StereoVideoProcessingError: LocalizedError {
    case invalidDepth
    case metalUnavailable
    case pixelBufferUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidDepth: "奥行きを推定できませんでした"
        case .metalUnavailable: "立体映像の合成に失敗しました"
        case .pixelBufferUnavailable: "映像フレームを準備できませんでした"
        }
    }
}
