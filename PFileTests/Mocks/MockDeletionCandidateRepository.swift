@testable import PFile
import Foundation

@MainActor
final class MockDeletionCandidateRepository: DeletionCandidateRepository {

    var shouldThrow = false
    private(set) var addCallCount = 0
    private(set) var removeCallCount = 0
    private var candidates: [DeletionCandidate]

    init(candidates: [DeletionCandidate] = []) {
        self.candidates = candidates
    }

    func fetch(connectionId: UUID) async throws -> [DeletionCandidate] {
        if shouldThrow { throw TestError.mock }
        return candidates.filter { $0.connectionId == connectionId }.sorted { $0.addedAt < $1.addedAt }
    }

    func contains(connectionId: UUID, path: String) async throws -> Bool {
        if shouldThrow { throw TestError.mock }
        return candidates.contains { $0.connectionId == connectionId && $0.path == path }
    }

    func add(connectionId: UUID, locationKey: String, item: DirectoryItem) async throws {
        addCallCount += 1
        if try await contains(connectionId: connectionId, path: item.path) { return }
        candidates.append(DeletionCandidate(
            connectionId: connectionId,
            locationKey: locationKey,
            path: item.path,
            name: item.name,
            fileSize: item.size,
            fileId: item.fileId
        ))
    }

    func remove(connectionId: UUID, path: String) async throws {
        removeCallCount += 1
        if shouldThrow { throw TestError.mock }
        candidates.removeAll { $0.connectionId == connectionId && $0.path == path }
    }
}
