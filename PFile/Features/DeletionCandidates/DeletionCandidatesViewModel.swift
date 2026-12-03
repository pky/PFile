import Foundation
import Observation

@Observable
@MainActor
final class DeletionCandidatesViewModel {
    private(set) var candidates: [DeletionCandidate] = []
    private(set) var isDeleting = false
    var isConfirmingDeletion = false
    private(set) var errorMessage: String?
    private(set) var failedPaths: Set<String> = []

    private let connectionId: UUID
    private let locationKey: String?
    private let candidateRepository: any DeletionCandidateRepository
    private let fileRepository: any FileRepository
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
        self.fileRepository = fileRepository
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

        let deletionTargets = candidates.map { (path: $0.path, fileSize: $0.fileSize, locationKey: $0.locationKey) }
        failedPaths = []
        errorMessage = nil
        var directoryListings: [String: Result<[DirectoryItem], Error>] = [:]
        var deletionFailureCount = 0
        var deletionFailureReason: String?
        var candidateRemovalFailureCount = 0

        for (path, fileSize, markedLocationKey) in deletionTargets {
            do {
                guard let locationKey, markedLocationKey == locationKey else {
                    throw DeletionCheckError.locationMismatch
                }
                try Task.checkCancellation()
                let parent = (path as NSString).deletingLastPathComponent
                let parentPath = parent.isEmpty ? "/" : parent
                let listing: Result<[DirectoryItem], Error>
                if let cachedListing = directoryListings[parentPath] {
                    listing = cachedListing
                } else {
                    do {
                        listing = .success(try await fileRepository.listDirectory(at: parentPath))
                    } catch {
                        listing = .failure(error)
                    }
                    directoryListings[parentPath] = listing
                }

                try validateDeletion(at: path, fileSize: fileSize, items: listing.get())
                try Task.checkCancellation()
                try await fileRepository.delete(at: path)
            } catch {
                failedPaths.insert(path)
                deletionFailureCount += 1
                if deletionFailureReason == nil || (error as? DeletionCheckError) == .locationMismatch {
                    deletionFailureReason = error.localizedDescription
                }
                continue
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
        if candidateRemovalFailureCount > 0 {
            messages.append("\(candidateRemovalFailureCount)件はNASから削除しましたが、候補から外せませんでした。")
        }
        if let errorMessage {
            messages.append(errorMessage)
        }
        errorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private func validateDeletion(at path: String, fileSize: Int64?, items: [DirectoryItem]) throws {
        let name = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        let item = items.first { $0.path == path } ?? items.first {
            $0.name.precomposedStringWithCanonicalMapping == name
        }
        guard let item else { throw DeletionCheckError.missingItem }
        guard !item.isDirectory else { throw DeletionCheckError.directory }
        if let fileSize, let currentSize = item.size, fileSize != currentSize {
            throw DeletionCheckError.sizeMismatch
        }
    }

    private enum DeletionCheckError: LocalizedError {
        case locationMismatch
        case missingItem
        case directory
        case sizeMismatch

        var errorDescription: String? {
            switch self {
            case .locationMismatch: "印を付けたときと接続先が変わっています。"
            case .missingItem: "親ディレクトリの一覧に対象のファイルがありません。"
            case .directory: "対象がディレクトリに変わっています。"
            case .sizeMismatch: "候補に追加したときとファイルサイズが異なります。"
            }
        }
    }

    private func removeCandidate(at path: String) async throws {
        let remaining = candidates.filter { $0.path != path }
        try await candidateRepository.remove(connectionId: connectionId, path: path)
        candidates = remaining
    }
}
