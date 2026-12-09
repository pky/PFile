import Foundation
import Observation

@Observable
@MainActor
final class DeletionCandidatesViewModel {
    private(set) var candidates: [DeletionCandidate] = []
    private(set) var isDeleting = false
    var isConfirmingDeletion = false
    private(set) var errorMessage: String?
    private(set) var resultMessage: String?
    private(set) var failedPaths: Set<String> = []

    private let connectionId: UUID
    private let locationKey: String?
    private let candidateRepository: any DeletionCandidateRepository
    private let remoteFileDeleter: RemoteFileDeleter
    private var isUnmarking = false

    init(
        connectionId: UUID,
        locationKey: String?,
        candidateRepository: any DeletionCandidateRepository,
        fileRepository: any FileRepository
    ) {
        self.connectionId = connectionId
        self.locationKey = locationKey
        self.candidateRepository = candidateRepository
        self.remoteFileDeleter = RemoteFileDeleter(fileRepository: fileRepository)
    }

    func load() async {
        do {
            candidates = try await candidateRepository.fetch(connectionId: connectionId)
            errorMessage = nil
        } catch {
            errorMessage = "削除候補を読み込めませんでした。"
        }
    }

    func unmark(_ candidate: DeletionCandidate) async {
        guard !isDeleting, !isConfirmingDeletion, !isUnmarking, candidate.connectionId == connectionId else { return }
        isUnmarking = true
        defer { isUnmarking = false }
        let path = candidate.path

        do {
            try await removeCandidate(at: path)
            await load()
        } catch {
            errorMessage = "候補から外せませんでした。"
        }
    }

    func requestDeletion() {
        guard !candidates.isEmpty, !isDeleting, !isUnmarking else { return }
        isConfirmingDeletion = true
    }

    func cancelDeletion() {
        isConfirmingDeletion = false
    }

    func confirmDeletion() async {
        guard isConfirmingDeletion, !isDeleting, !isUnmarking else { return }
        isConfirmingDeletion = false
        isDeleting = true
        defer { isDeleting = false }

        let deletionTargets = candidates.map { candidate in
            let target = RemoteFileDeletionTarget(
                path: candidate.path,
                name: candidate.name,
                fileSize: candidate.fileSize,
                fileId: candidate.fileId
            )
            return (target, candidate.locationKey)
        }
        failedPaths = []
        errorMessage = nil
        resultMessage = nil
        var deletedCount = 0
        var totalBytes: Int64 = 0
        var deletionFailureCount = 0
        var deletionFailureReason: String?
        var unconfirmedCount = 0
        var candidateRemovalFailureCount = 0

        for (target, markedLocationKey) in deletionTargets {
            let path = target.path
            let outcome: RemoteFileDeletionOutcome
            do {
                guard let locationKey, markedLocationKey == locationKey else {
                    throw DeletionCheckError.locationMismatch
                }
                outcome = try await remoteFileDeleter.delete(target)
            } catch {
                failedPaths.insert(path)
                deletionFailureCount += 1
                if deletionFailureReason == nil || (error as? DeletionCheckError) == .locationMismatch {
                    deletionFailureReason = deletionFailureMessage(for: error)
                }
                continue
            }

            if outcome.isConfirmedGone {
                deletedCount += 1
                totalBytes += outcome.deletedBytes
            } else {
                unconfirmedCount += 1
            }
            do {
                try await removeCandidate(at: path)
            } catch {
                failedPaths.insert(path)
                candidateRemovalFailureCount += 1
            }
        }

        await load()
        var messages: [String] = []
        if let deletionFailureReason {
            messages.append("\(deletionFailureCount)件を削除できませんでした。\(deletionFailureReason)")
        }
        if let unconfirmedMessage = RemoteFileDeletionSummary.unconfirmedMessage(count: unconfirmedCount) {
            messages.append(unconfirmedMessage)
        }
        if candidateRemovalFailureCount > 0 {
            messages.append("\(candidateRemovalFailureCount)件はNASから削除しましたが、候補から外せませんでした。")
        }
        if let errorMessage {
            messages.append(errorMessage)
        }
        errorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
        resultMessage = RemoteFileDeletionSummary.message(deletedCount: deletedCount, totalBytes: totalBytes)
    }

    private func deletionFailureMessage(for error: any Error) -> String {
        switch error as? RemoteFileDeletionError {
        case .emptyName: "印を付けたときの名前がないため削除できません。印を付け直してください。"
        case .fileIdMismatch: "印を付けたときとファイルが変わっています。"
        case .sizeMismatch: "候補に追加したときとファイルサイズが異なります。"
        default: error.localizedDescription
        }
    }

    private enum DeletionCheckError: LocalizedError {
        case locationMismatch

        var errorDescription: String? {
            "印を付けたときと接続先が変わっています。"
        }
    }

    private func removeCandidate(at path: String) async throws {
        let remaining = candidates.filter { $0.path != path }
        try await candidateRepository.remove(connectionId: connectionId, path: path)
        candidates = remaining
    }
}
