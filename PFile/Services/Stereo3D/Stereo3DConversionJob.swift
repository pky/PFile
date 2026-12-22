import CryptoKit
import Foundation

enum Stereo3DFileNaming {
    static func outputName(for sourceName: String) -> String {
        (sourceName as NSString).deletingPathExtension + "_3D.mp4"
    }

    static func temporaryUploadName(for outputName: String) -> String {
        let normalizedOutputName = outputName.precomposedStringWithCanonicalMapping
        let name = ".\(normalizedOutputName).part"
        // SMB が送信前に NFC に正規化するため、正規化後のバイト数で上限を判定する。
        guard name.utf8.count > 255 else { return name }
        let digest = SHA256.hash(data: Data(normalizedOutputName.utf8))
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return ".\(prefix).part"
    }
}

protocol StereoVideoConverting: Sendable {
    func convert(input: URL, output: URL, progress: @escaping @Sendable (Double) -> Void) async throws
}

enum Stereo3DConversionPhase: Equatable {
    case checking
    case downloading(Double)
    case converting(Double)
    case uploading
    case finished(outputPath: String)
}

enum Stereo3DConversionError: Error, Equatable {
    case outputAlreadyExists(path: String)
    case modelUnavailable
    case unsupportedFormat
}

@MainActor
final class Stereo3DConversionJob {
    private let fileRepository: any FileRepository
    private let converter: any StereoVideoConverting
    private let workDirectory: URL

    init(
        fileRepository: any FileRepository,
        converter: any StereoVideoConverting,
        workDirectory: URL
    ) {
        self.fileRepository = fileRepository
        self.converter = converter
        self.workDirectory = workDirectory
    }

    func run(sourcePath: String, onPhase: @escaping (Stereo3DConversionPhase) -> Void) async throws -> String {
        let source = sourcePath as NSString
        let parent = source.deletingLastPathComponent as NSString
        let outputName = Stereo3DFileNaming.outputName(for: source.lastPathComponent)
        let outputPath = parent.appendingPathComponent(outputName)

        onPhase(.checking)
        try await checkOutputIsAvailable(at: outputPath)

        let jobDirectory = workDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: jobDirectory) }
        let input = jobDirectory.appendingPathComponent(source.lastPathComponent)
        let output = jobDirectory.appendingPathComponent(outputName)

        try await withProgress({ onPhase(.downloading($0)) }) { progress in
            try await fileRepository.download(from: sourcePath, to: input, progress: progress)
        }
        try Task.checkCancellation()

        try await withProgress({ onPhase(.converting($0)) }) { progress in
            try await converter.convert(input: input, output: output, progress: progress)
        }

        try Task.checkCancellation()

        let temporaryName = Stereo3DFileNaming.temporaryUploadName(for: outputName)
        let temporaryPath = parent.appendingPathComponent(temporaryName)
        // 同じ名前のディレクトリがあっても中身ごと消さないよう、ファイルだけを消す API を使う。
        let deleteTemporaryFile = { [fileRepository] in
            try await fileRepository.deleteFile(inDirectory: parent as String, rawName: temporaryName)
        }

        onPhase(.uploading)
        try await checkOutputIsAvailable(at: outputPath)
        let temporaryFileExists = try await fileRepository.fileExists(at: temporaryPath)
        try Task.checkCancellation()
        if temporaryFileExists {
            try? await deleteTemporaryFile()
        }
        try Task.checkCancellation()
        do {
            try await fileRepository.upload(from: output, to: temporaryPath, progress: nil)
            try await checkOutputIsAvailable(at: outputPath)
            try await fileRepository.rename(at: temporaryPath, to: outputName)
        } catch {
            // ジョブがキャンセル済みでも後片付けは最後まで待つ。
            await Task { try? await deleteTemporaryFile() }.value
            throw error
        }

        onPhase(.finished(outputPath: outputPath))
        return outputPath
    }

    private func checkOutputIsAvailable(at path: String) async throws {
        try Task.checkCancellation()
        let exists = try await fileRepository.fileExists(at: path)
        try Task.checkCancellation()
        if exists {
            throw Stereo3DConversionError.outputAlreadyExists(path: path)
        }
    }

    private func withProgress(
        _ onProgress: @escaping (Double) -> Void,
        operation: (@escaping @Sendable (Double) -> Void) async throws -> Void
    ) async throws {
        let (stream, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        onProgress(0)
        let observer = Task {
            for await value in stream where !Task.isCancelled {
                onProgress(value)
            }
        }
        defer {
            observer.cancel()
            continuation.finish()
        }

        try Task.checkCancellation()
        try await operation { value in
            continuation.yield(value.isFinite ? min(max(value, 0), 1) : 0)
        }
    }
}
