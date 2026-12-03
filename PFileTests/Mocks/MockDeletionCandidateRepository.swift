@testable import PFile
import Foundation

@MainActor
final class MockDeletionCandidateRepository: DeletionCandidateRepository {

    var shouldThrow = false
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

    func add(connectionId: UUID, item: DirectoryItem) async throws {
        if try await contains(connectionId: connectionId, path: item.path) { return }
        candidates.append(DeletionCandidate(
            connectionId: connectionId,
            path: item.path,
            name: item.name,
            fileSize: item.size
        ))
    }

    func remove(connectionId: UUID, path: String) async throws {
        if shouldThrow { throw TestError.mock }
        candidates.removeAll { $0.connectionId == connectionId && $0.path == path }
    }
}
