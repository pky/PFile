import Foundation
import SwiftData

@MainActor
final class DeletionCandidateRepositoryImpl: DeletionCandidateRepository {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func fetch(connectionId: UUID) async throws -> [DeletionCandidate] {
        let descriptor = FetchDescriptor<DeletionCandidate>(
            predicate: #Predicate { $0.connectionId == connectionId },
            sortBy: [SortDescriptor(\.addedAt)]
        )
        return try context.fetch(descriptor)
    }

    func contains(connectionId: UUID, path: String) async throws -> Bool {
        try findCandidate(connectionId: connectionId, path: path) != nil
    }

    func add(connectionId: UUID, locationKey: String, item: DirectoryItem) async throws {
        guard !item.isDirectory,
              try findCandidate(connectionId: connectionId, path: item.path) == nil else { return }

        context.insert(DeletionCandidate(
            connectionId: connectionId,
            locationKey: locationKey,
            path: item.path,
            name: item.name,
            fileSize: item.size,
            fileId: item.fileId
        ))
        try save()
    }

    func remove(connectionId: UUID, path: String) async throws {
        guard let candidate = try findCandidate(connectionId: connectionId, path: path) else { return }
        context.delete(candidate)
        try save()
    }

    private func findCandidate(connectionId: UUID, path: String) throws -> DeletionCandidate? {
        var descriptor = FetchDescriptor<DeletionCandidate>(
            predicate: #Predicate { $0.connectionId == connectionId && $0.path == path }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func save() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
