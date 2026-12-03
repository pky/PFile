@testable import PFile
import Foundation
import Testing

@MainActor
struct DeletionMarkViewModelTests {

    private let locationKey = "nas.example.local|445|share"
    private let movie = DirectoryItem(
        name: "sample.mp4",
        path: "/Movies/sample.mp4",
        itemType: .video,
        size: 1_024,
        modifiedAt: nil,
        createdAt: nil
    )

    @Test("印のない動画を切り替えると削除候補に入る")
    func toggle_unmarkedVideo_addsCandidate() async throws {
        let connectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: locationKey, repository: repository)

        await viewModel.toggle(movie)

        let candidates = try await repository.fetch(connectionId: connectionId)
        #expect(candidates.map(\.path) == [movie.path])
        #expect(candidates.map(\.locationKey) == [locationKey])
        #expect(viewModel.isMarked)
    }

    @Test("接続先を確かめられなければ印の追加も解除もせずにエラーを出す", arguments: [false, true])
    func toggle_missingLocationKey_keepsCandidatesAndReportsError(initiallyMarked: Bool) async throws {
        let connectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        if initiallyMarked {
            try await repository.add(connectionId: connectionId, locationKey: locationKey, item: movie)
        }
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: nil, repository: repository)
        await viewModel.refresh(for: movie)
        let initialMark = viewModel.isMarked
        let initialAddCallCount = repository.addCallCount

        await viewModel.toggle(movie)

        let candidates = try await repository.fetch(connectionId: connectionId)
        #expect(candidates.map(\.path) == (initiallyMarked ? [movie.path] : []))
        #expect(repository.addCallCount == initialAddCallCount)
        #expect(repository.removeCallCount == 0)
        #expect(viewModel.isMarked == initialMark)
        #expect(viewModel.errorMessage == "接続先を確かめられないため、印を付けられません。")
    }

    @Test("同じ動画の印をもう一度切り替えると削除候補から外れる")
    func toggle_markedVideo_removesCandidate() async throws {
        let connectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: locationKey, repository: repository)
        await viewModel.toggle(movie)
        try #require(viewModel.isMarked)

        await viewModel.toggle(movie)

        let candidates = try await repository.fetch(connectionId: connectionId)
        #expect(candidates.isEmpty)
        #expect(!viewModel.isMarked)
    }

    @Test("ディレクトリを切り替えても削除候補に入らない")
    func toggle_directory_doesNotAddCandidate() async throws {
        let connectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: locationKey, repository: repository)
        let directory = DirectoryItem(
            name: "Movies",
            path: "/Movies",
            itemType: .directory,
            size: nil,
            modifiedAt: nil,
            createdAt: nil
        )

        await viewModel.toggle(directory)

        let candidates = try await repository.fetch(connectionId: connectionId)
        #expect(candidates.isEmpty)
        #expect(!viewModel.isMarked)
    }

    @Test("別の接続にある同じパスの候補は印ありと扱わない")
    func refresh_samePathOnDifferentConnection_isUnmarked() async throws {
        let connectionId = UUID()
        let otherConnectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: locationKey, repository: repository)
        let markedMovie = DirectoryItem(
            name: "marked.mp4",
            path: "/Movies/marked.mp4",
            itemType: .video,
            size: nil,
            modifiedAt: nil,
            createdAt: nil
        )
        try await repository.add(connectionId: connectionId, locationKey: locationKey, item: markedMovie)
        try await repository.add(connectionId: otherConnectionId, locationKey: locationKey, item: movie)
        await viewModel.refresh(for: markedMovie)
        try #require(viewModel.isMarked)

        await viewModel.refresh(for: movie)

        #expect(!viewModel.isMarked)
    }

    @Test("候補の追加や解除に失敗すると印を保持してエラーを出す", arguments: [false, true])
    func toggle_repositoryFailure_keepsMarkAndReportsError(initiallyMarked: Bool) async throws {
        let connectionId = UUID()
        let repository = MockDeletionCandidateRepository()
        let viewModel = DeletionMarkViewModel(connectionId: connectionId, locationKey: locationKey, repository: repository)
        if initiallyMarked {
            try await repository.add(connectionId: connectionId, locationKey: locationKey, item: movie)
            await viewModel.refresh(for: movie)
        }
        try #require(viewModel.isMarked == initiallyMarked)
        repository.shouldThrow = true

        await viewModel.toggle(movie)

        #expect(viewModel.isMarked == initiallyMarked)
        #expect(viewModel.errorMessage != nil)
    }
}
