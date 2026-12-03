@testable import PFile
import Foundation
import Testing

@MainActor
struct DeletionCandidatesViewModelTests {

    private let firstPath = "/Movies/first.mp4"
    private let secondPath = "/Movies/second.mp4"
    private let thirdPath = "/Movies/third.mp4"

    @Test("削除を承認すると候補の全パスを1回ずつ削除して一覧から外す")
    func confirmDeletion_afterRequest_deletesEachCandidateOnce() async throws {
        let fixture = await makeFixture()

        fixture.viewModel.requestDeletion()
        #expect(fixture.viewModel.isConfirmingDeletion)
        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        #expect(fixture.viewModel.candidates.isEmpty)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.isEmpty)
    }

    @Test("削除をキャンセルするとファイルも候補も残る")
    func cancelDeletion_keepsCandidatesWithoutDeletingFiles() async {
        let fixture = await makeFixture()
        fixture.viewModel.requestDeletion()

        fixture.viewModel.cancelDeletion()
        #expect(!fixture.viewModel.isConfirmingDeletion)
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
    }

    @Test("削除の確認を要求せずに承認を呼んでもファイルは削除されない")
    func confirmDeletion_withoutRequest_doesNotDeleteFiles() async {
        let fixture = await makeFixture()

        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [firstPath, secondPath, thirdPath])
    }

    @Test("3件のうち削除に失敗した1件だけ候補に残してエラーを出す")
    func confirmDeletion_oneFailure_keepsOnlyFailedCandidate() async throws {
        let fixture = await makeFixture()
        fixture.fileRepository.failingDeletePaths = [secondPath]

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, thirdPath])
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath])
        #expect(fixture.viewModel.failedPaths == [secondPath])
        #expect(fixture.viewModel.errorMessage != nil)
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.map(\.path) == [secondPath])
    }

    @Test("削除を承認しても別の接続の候補とファイルは残る")
    func confirmDeletion_doesNotDeleteOtherConnectionsCandidates() async throws {
        let otherConnectionId = UUID()
        let otherPath = "/Movies/other.mp4"
        let fixture = await makeFixture(additionalCandidates: [
            DeletionCandidate(connectionId: otherConnectionId, path: otherPath, name: "other.mp4"),
            DeletionCandidate(connectionId: otherConnectionId, path: firstPath, name: "first.mp4"),
        ])

        fixture.viewModel.requestDeletion()
        await fixture.viewModel.confirmDeletion()

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        let remaining = try await fixture.candidateRepository.fetch(connectionId: otherConnectionId)
        #expect(remaining.map(\.path).sorted() == [firstPath, otherPath])
    }

    @Test("2つのタスクで承認しても各パスの削除は1回だけ")
    func confirmDeletion_overlappingTasks_deleteEachCandidateOnce() async {
        let fixture = await makeFixture()
        let deletionStarted = AsyncStream<Void>.makeStream()
        let resumeDeletion = AsyncStream<Void>.makeStream()
        var isFirstDelete = true
        fixture.fileRepository.beforeDelete = {
            guard isFirstDelete else { return }
            isFirstDelete = false
            deletionStarted.continuation.finish()
            for await _ in resumeDeletion.stream {}
        }

        fixture.viewModel.requestDeletion()
        let firstTask = Task { @MainActor in
            await fixture.viewModel.confirmDeletion()
            deletionStarted.continuation.finish()
        }
        for await _ in deletionStarted.stream {}
        #expect(fixture.viewModel.isDeleting)

        fixture.viewModel.requestDeletion()
        #expect(!fixture.viewModel.isConfirmingDeletion)
        let secondTask = Task { @MainActor in
            await fixture.viewModel.confirmDeletion()
        }
        await secondTask.value
        resumeDeletion.continuation.finish()
        await firstTask.value

        #expect(fixture.fileRepository.deletedPaths == [firstPath, secondPath, thirdPath])
        #expect(!fixture.viewModel.isDeleting)
    }

    @Test("印を外すと候補から消え、ファイルは削除されない")
    func unmark_removesOnlyCandidate() async throws {
        let fixture = await makeFixture()
        let candidate = try #require(fixture.viewModel.candidates.first)

        await fixture.viewModel.unmark(candidate)

        #expect(fixture.fileRepository.deletedPaths.isEmpty)
        #expect(fixture.viewModel.candidates.map(\.path) == [secondPath, thirdPath])
        let remaining = try await fixture.candidateRepository.fetch(connectionId: fixture.connectionId)
        #expect(remaining.map(\.path) == [secondPath, thirdPath])
    }

    @Test("候補が空なら削除の確認を表示しない")
    func requestDeletion_withoutCandidates_doesNotShowConfirmation() async {
        let fixture = await makeFixture(includeCandidates: false)

        fixture.viewModel.requestDeletion()

        #expect(!fixture.viewModel.isConfirmingDeletion)
    }

    private func makeFixture(
        includeCandidates: Bool = true,
        additionalCandidates: [DeletionCandidate] = []
    ) async -> Fixture {
        let connectionId = UUID()
        let paths = includeCandidates ? [firstPath, secondPath, thirdPath] : []
        let candidates = paths.enumerated().map { index, path in
            DeletionCandidate(
                connectionId: connectionId,
                path: path,
                name: (path as NSString).lastPathComponent,
                addedAt: Date(timeIntervalSinceReferenceDate: TimeInterval(index))
            )
        }
        let candidateRepository = MockDeletionCandidateRepository(candidates: candidates + additionalCandidates)
        let fileRepository = MockFileRepository()
        let viewModel = DeletionCandidatesViewModel(
            connectionId: connectionId,
            candidateRepository: candidateRepository,
            fileRepository: fileRepository
        )
        await viewModel.load()
        return Fixture(
            connectionId: connectionId,
            candidateRepository: candidateRepository,
            fileRepository: fileRepository,
            viewModel: viewModel
        )
    }

    private struct Fixture {
        let connectionId: UUID
        let candidateRepository: MockDeletionCandidateRepository
        let fileRepository: MockFileRepository
        let viewModel: DeletionCandidatesViewModel
    }
}
