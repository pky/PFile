@testable import PFile
import Foundation
import SwiftData
import Testing

@MainActor
struct DeletionCandidateRepositoryImplTests {

    private let locationKey = "nas.example.local|445|share"
    private let movie = DirectoryItem(
        name: "sample.mp4",
        path: "/Movies/sample.mp4",
        itemType: .video,
        size: 1_024,
        modifiedAt: nil,
        createdAt: nil
    )

    @Test("候補の追加時にファイル ID を保存し、取得時に読み出せる")
    func add_itemWithFileId_persistsFileId() async throws {
        let container = try makeContainer()
        let repository = DeletionCandidateRepositoryImpl(context: container.mainContext)
        let connectionId = UUID()
        var item = movie
        item.fileId = 42

        try await repository.add(connectionId: connectionId, locationKey: locationKey, item: item)

        let reader = DeletionCandidateRepositoryImpl(context: ModelContext(container))
        let candidates = try await reader.fetch(connectionId: connectionId)
        #expect(candidates.map(\.fileId) == [42])
    }

    @Test("同じ接続とパスを2回追加しても候補は1件になる")
    func add_duplicateConnectionAndPath_keepsOneCandidate() async throws {
        let container = try makeContainer()
        let repository = DeletionCandidateRepositoryImpl(context: container.mainContext)
        let connectionId = UUID()

        try await repository.add(connectionId: connectionId, locationKey: locationKey, item: movie)
        try await repository.add(connectionId: connectionId, locationKey: locationKey, item: movie)

        let candidates = try await repository.fetch(connectionId: connectionId)
        #expect(candidates.map(\.path) == [movie.path])
    }

    @Test("同じパスが複数の接続にあっても指定した接続の候補だけを取得する")
    func fetch_samePathOnDifferentConnections_keepsCandidatesSeparate() async throws {
        let container = try makeContainer()
        let repository = DeletionCandidateRepositoryImpl(context: container.mainContext)
        let firstConnectionId = UUID()
        let secondConnectionId = UUID()
        try await repository.add(connectionId: firstConnectionId, locationKey: locationKey, item: movie)
        try await repository.add(connectionId: secondConnectionId, locationKey: locationKey, item: movie)

        let firstCandidates = try await repository.fetch(connectionId: firstConnectionId)
        let secondCandidates = try await repository.fetch(connectionId: secondConnectionId)

        #expect(firstCandidates.map(\.connectionId) == [firstConnectionId])
        #expect(secondCandidates.map(\.connectionId) == [secondConnectionId])
    }

    @Test("候補を外すと一覧と登録判定から消え、別の接続の同じパスは残る")
    func remove_existingCandidate_removesOnlyMatchingConnectionAndPath() async throws {
        let container = try makeContainer()
        let repository = DeletionCandidateRepositoryImpl(context: container.mainContext)
        let connectionId = UUID()
        let otherConnectionId = UUID()
        try await repository.add(connectionId: connectionId, locationKey: locationKey, item: movie)
        try await repository.add(connectionId: otherConnectionId, locationKey: locationKey, item: movie)
        let existed = try await repository.contains(connectionId: connectionId, path: movie.path)
        try #require(existed)

        try await repository.remove(connectionId: connectionId, path: movie.path)

        let candidates = try await repository.fetch(connectionId: connectionId)
        let exists = try await repository.contains(connectionId: connectionId, path: movie.path)
        let existsOnOtherConnection = try await repository.contains(connectionId: otherConnectionId, path: movie.path)
        #expect(candidates.isEmpty)
        #expect(!exists)
        #expect(existsOnOtherConnection)
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([DeletionCandidate.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: configuration)
    }
}
