import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class Stereo3DConversionViewModel: Identifiable {
    enum State {
        case running(Stereo3DConversionPhase)
        case finished(outputPath: String, elapsed: Duration)
        case failed(String)
    }

    private(set) var state = State.running(.checking)
    private let sourcePath: String
    private let fileRepository: any FileRepository
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    init(sourcePath: String, fileRepository: any FileRepository) {
        self.sourcePath = sourcePath
        self.fileRepository = fileRepository
    }

    func start() {
        guard isRunning, task == nil else { return }
        task = Task {
            let application = UIApplication.shared
            let previousIdleTimerSetting = application.isIdleTimerDisabled
            application.isIdleTimerDisabled = true
            defer {
                application.isIdleTimerDisabled = previousIdleTimerSetting
                task = nil
            }

            do {
                try Task.checkCancellation()
                let pathExtension = (sourcePath as NSString).pathExtension.lowercased()
                guard ["mp4", "m4v", "mov"].contains(pathExtension) else {
                    throw Stereo3DConversionError.unsupportedFormat
                }
                guard StereoDepthEstimator.modelURL != nil else {
                    throw Stereo3DConversionError.modelUnavailable
                }

                let fileManager = FileManager.default
                let workDirectory = fileManager.temporaryDirectory
                    .appendingPathComponent("Stereo3D", isDirectory: true)
                try fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
                // 変換シートの表示中はほかの操作ができないため、同時に動く変換は1つだけ。
                for item in try fileManager.contentsOfDirectory(at: workDirectory, includingPropertiesForKeys: nil) {
                    try fileManager.removeItem(at: item)
                }
                let job = Stereo3DConversionJob(
                    fileRepository: fileRepository,
                    converter: StereoVideoConverter(),
                    workDirectory: workDirectory
                )
                let clock = ContinuousClock()
                var downloadStartedAt: ContinuousClock.Instant?
                _ = try await job.run(sourcePath: sourcePath) { phase in
                    if case .downloading = phase, downloadStartedAt == nil {
                        downloadStartedAt = clock.now
                    }
                    if case .finished(let outputPath) = phase {
                        let finishedAt = clock.now
                        let elapsed = (downloadStartedAt ?? finishedAt).duration(to: finishedAt)
                        self.state = .finished(outputPath: outputPath, elapsed: elapsed)
                    } else {
                        self.state = .running(phase)
                    }
                }
            } catch {
                state = .failed(Self.message(for: error))
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    private static func message(for error: Error) -> String {
        switch error {
        case is CancellationError:
            "キャンセルしました"
        case Stereo3DConversionError.outputAlreadyExists:
            "同じ名前の 3D 動画がすでにあります"
        case Stereo3DConversionError.modelUnavailable:
            "奥行き推定のモデルが入っていません"
        case Stereo3DConversionError.unsupportedFormat:
            "この動画の形式は 3D に変換できません"
        default:
            error.localizedDescription
        }
    }
}
