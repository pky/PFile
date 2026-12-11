@testable import PFile
import Foundation
import Testing

@MainActor
struct FileBrowserSelectionDeletionTests {

    private let parentPath = "/Movies"
    private var first: DirectoryItem { makeVideo(named: "first.mp4", fileId: 101) }
    private var second: DirectoryItem { makeVideo(named: "second-\u{304B}\u{3099}.mp4", fileId: 102) }
    private var folder: DirectoryItem {
        DirectoryItem(
            name: "Archive",
            path: "\(parentPath)/Archive",
            itemType: .directory,
            size: nil,
            modifiedAt: nil,
            createdAt: nil
        )
    }

    @Test("選択中の動画だけを元の名前と親パスで削除し、一覧を再取得する")
    func confirmSelectionDeletion_deletesFilesAndReloads() async {
        let fixture = await makeFixture(selecting: [second, folder, first])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository

        #expect(vm.deletableSelectedItems.map(\.path) == [first.path, second.path])
        vm.requestSelectionDeletion()
        #expect(vm.isConfirmingSelectionDeletion)
        #expect(repository.deletedRawNames.isEmpty)
        #expect(repository.deletedAtPathCalls.isEmpty)

        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedPaths == [first.path, second.path])
        #expect(repository.deletedDirectories == [parentPath, parentPath])
        #expect(repository.deletedRawNames.map { Array($0.utf8) } == [Array(first.name.utf8), Array(second.name.utf8)])
        #expect(repository.deletedAtPathCalls.isEmpty)
        #expect(repository.items.map(\.path) == [folder.path])
        #expect(fixture.browserRepository.listedPaths == [parentPath, parentPath])
        #expect(vm.items.map(\.path) == [folder.path])
        #expect(vm.selectedPaths == [folder.path])
        #expect(vm.selectionDeletionErrorMessage == nil)
    }

    @Test("選択した動画がすべて消えたら削除した件数と合計サイズを表示する")
    func selectionDeletion_reportsCountAndSize() async {
        let fixture = await makeFixture(selecting: [first, second, folder])
        let vm = fixture.viewModel

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: fixture.deletionRepository)

        let size = ByteCountFormatter.string(fromByteCount: (first.size ?? 0) + (second.size ?? 0), countStyle: .file)
        #expect(vm.selectionDeletionResultMessage?.contains("2件をNASから削除しました") == true)
        #expect(vm.selectionDeletionResultMessage?.contains(size) == true)
    }

    @Test("一部の動画を削除後に再確認できないときは、確認できた動画だけを削除結果に含める")
    func partialSelectionDeletion_reportsVerifiedCountAndSize() async {
        let fixture = await makeFixture(selecting: [first, second])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        let removeFromBrowser = repository.afterDelete
        repository.afterDelete = { [weak repository] path in
            removeFromBrowser?(path)
            if path == second.path {
                repository?.failingListPaths.insert(parentPath)
            }
        }

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        let size = ByteCountFormatter.string(fromByteCount: first.size ?? 0, countStyle: .file)
        #expect(repository.deletedPaths == [first.path, second.path])
        #expect(vm.selectionDeletionResultMessage?.contains("1件をNASから削除しました") == true)
        #expect(vm.selectionDeletionResultMessage?.contains(size) == true)
        #expect(vm.selectionDeletionErrorMessage?.contains("1件は削除を実行しましたが") == true)
        #expect(vm.selectedPaths.isEmpty)
    }

    @Test("削除後も一覧に残る動画は選択から外し、確認できなかった旨を表示する")
    func unconfirmedSelectionDeletion_removesSelectionWhenItemRemains() async {
        let item = first
        let fixture = await makeFixture(selecting: [item])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        repository.afterDelete = { [weak repository] _ in
            repository?.items.append(item)
        }

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedPaths == [item.path])
        #expect(vm.items.contains { $0.path == item.path })
        #expect(vm.selectionDeletionResultMessage == nil)
        #expect(vm.selectionDeletionErrorMessage?.contains("1件は削除を実行しましたが") == true)
        #expect(vm.selectedPaths.isEmpty)
    }

    @Test("選択した動画がすべてサイズの照合で止まったら前回の削除結果を消す")
    func selectionDeletionSizeMismatch_clearsPreviousResult() async {
        let fixture = await makeFixture(selecting: [first])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        repository.items = [makeVideo(named: first.name, size: 2048, fileId: first.fileId), second, folder]
        vm.selectionDeletionResultMessage = "前回の削除結果"

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedPaths.isEmpty)
        #expect(vm.selectionDeletionResultMessage == nil)
    }

    @Test("確認を要求していない場合とキャンセル後は、承認しても削除しない", arguments: [false, true])
    func confirmSelectionDeletion_withoutActiveRequest_doesNotDelete(cancelsRequest: Bool) async {
        let fixture = await makeFixture(selecting: [first])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        if cancelsRequest {
            vm.requestSelectionDeletion()
            #expect(vm.isConfirmingSelectionDeletion)
            vm.cancelSelectionDeletion()
            #expect(!vm.isConfirmingSelectionDeletion)
        }

        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedRawNames.isEmpty)
        #expect(repository.deletedAtPathCalls.isEmpty)
        #expect(fixture.browserRepository.deletedRawNames.isEmpty)
        #expect(fixture.browserRepository.deletedAtPathCalls.isEmpty)
        #expect(vm.selectedPaths == [first.path])
    }

    @Test("選択が空かフォルダだけなら削除の確認を表示しない", arguments: [false, true])
    func requestSelectionDeletion_withoutFiles_doesNotConfirm(selectsFolder: Bool) async {
        let fixture = await makeFixture(selecting: selectsFolder ? [folder] : [])
        let vm = fixture.viewModel

        vm.requestSelectionDeletion()

        #expect(vm.deletableSelectedItems.isEmpty)
        #expect(!vm.isConfirmingSelectionDeletion)
    }

    enum ValidationFailure: CaseIterable, Sendable {
        case sizeMismatch
        case fileIdMismatch
        case missingItem
    }

    @Test("削除前の照合に失敗した動画だけを選択に残す", arguments: ValidationFailure.allCases)
    func confirmSelectionDeletion_validationFailure_keepsFailedSelection(failure: ValidationFailure) async {
        let fixture = await makeFixture(selecting: [first, second])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        let currentItems: [DirectoryItem]
        switch failure {
        case .sizeMismatch:
            let changed = makeVideo(named: second.name, size: 2048, fileId: second.fileId)
            currentItems = [first, changed, folder]
        case .fileIdMismatch:
            let changed = makeVideo(named: second.name, fileId: 103)
            currentItems = [first, changed, folder]
        case .missingItem:
            currentItems = [first, folder]
        }
        fixture.browserRepository.items = currentItems
        repository.items = currentItems

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedRawNames == [first.name])
        #expect(repository.deletedAtPathCalls.isEmpty)
        #expect(repository.deletedPaths == [first.path])
        #expect(vm.selectedPaths == [second.path])
        #expect(vm.selectionDeletionErrorMessage?.contains("1件") == true)
    }

    @Test("削除の呼び出しに失敗した動画は選択に残し、次の動画を削除する")
    func confirmSelectionDeletion_deleteFailure_keepsFailedSelection() async {
        let fixture = await makeFixture(selecting: [first, second])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        repository.failingDeletePaths = [first.path]

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedRawNames == [first.name, second.name])
        #expect(repository.deletedPaths == [second.path])
        #expect(vm.selectedPaths == [first.path])
        #expect(vm.selectionDeletionErrorMessage?.contains("1件") == true)
    }

    @Test("削除のエラー後に動画が消えていれば、削除した1件として表示して選択から外す")
    func confirmSelectionDeletion_deleteErrorAfterRemoval_reportsSuccess() async {
        let fixture = await makeFixture(selecting: [first])
        let vm = fixture.viewModel
        fixture.deletionRepository.deleteFileErrorAfterRemoval = TestError.mock

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: fixture.deletionRepository)

        #expect(!vm.items.contains { $0.path == first.path })
        #expect(vm.selectionDeletionErrorMessage == nil)
        #expect(vm.selectionDeletionResultMessage?.contains("1件をNASから削除しました") == true)
        #expect(vm.selectedPaths.isEmpty)
    }

    @Test("削除用の接続がなければ動画を削除せず、すべての選択を残す")
    func confirmSelectionDeletion_missingRepository_keepsSelection() async {
        let fixture = await makeFixture(selecting: [first, second])
        let vm = fixture.viewModel

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: nil)

        #expect(fixture.browserRepository.deletedRawNames.isEmpty)
        #expect(fixture.browserRepository.deletedAtPathCalls.isEmpty)
        #expect(vm.items.map(\.path).contains(first.path))
        #expect(vm.items.map(\.path).contains(second.path))
        #expect(vm.selectedPaths == [first.path, second.path])
        #expect(vm.selectionDeletionErrorMessage?.contains("2件") == true)
        #expect(vm.selectionDeletionErrorMessage?.contains("接続先を確認できないため削除できません。") == true)
    }

    @Test("削除中は進行状態を表示し、新しい確認を受け付けない")
    func confirmSelectionDeletion_whileDeleting_rejectsNewRequest() async {
        let fixture = await makeFixture(selecting: [first])
        let vm = fixture.viewModel
        let repository = fixture.deletionRepository
        repository.beforeDelete = {
            #expect(vm.isDeletingSelection)
            #expect(!vm.isConfirmingSelectionDeletion)
            vm.requestSelectionDeletion()
            #expect(!vm.isConfirmingSelectionDeletion)
        }

        vm.requestSelectionDeletion()
        await vm.confirmSelectionDeletion(using: repository)

        #expect(repository.deletedPaths == [first.path])
        #expect(!vm.isDeletingSelection)
    }

    private func makeVideo(named name: String, size: Int64 = 1024, fileId: UInt64?) -> DirectoryItem {
        DirectoryItem(
            name: name,
            path: "\(parentPath)/\(name)",
            itemType: .video,
            size: size,
            modifiedAt: nil,
            createdAt: nil,
            fileId: fileId
        )
    }

    private func makeFixture(selecting selection: [DirectoryItem]) async -> Fixture {
        let browserRepository = MockFileRepository()
        let deletionRepository = MockFileRepository()
        let items = [second, folder, first]
        browserRepository.items = items
        deletionRepository.items = items
        deletionRepository.afterDelete = { path in
            browserRepository.items.removeAll { $0.path == path }
        }

        let viewModel = FileBrowserViewModel(
            connection: ModelFactory.makeConnection(),
            fileRepository: browserRepository,
            startPath: parentPath
        )
        viewModel.sortKey = .name
        viewModel.sortOrder = .ascending
        await viewModel.loadDirectory()
        viewModel.toggleSelectMode()
        for item in selection {
            viewModel.toggleSelection(for: item)
        }

        return Fixture(
            viewModel: viewModel,
            browserRepository: browserRepository,
            deletionRepository: deletionRepository
        )
    }

    private struct Fixture {
        let viewModel: FileBrowserViewModel
        let browserRepository: MockFileRepository
        let deletionRepository: MockFileRepository
    }
}
