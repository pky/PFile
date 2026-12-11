@testable import PFile
import Testing

@MainActor
struct RemoteFileDeleterTests {
    private enum DeleteError: Error, Equatable {
        case close(code: Int)
    }

    private let parentPath = "/Movies"
    private let fileSize: Int64 = 1024
    private let deleteError = DeleteError.close(code: 1)

    @Test("削除のエラー後に別のUnicodeスカラー列の名前だけが残れば、削除前のサイズで成功を返す")
    func delete_errorAfterRemoval_confirmsGoneWithListedSize() async {
        let item = makeVideo(named: "\u{304B}\u{3099}.mp4")
        let remainingItem = makeVideo(named: "\u{304C}.mp4")
        let repository = MockFileRepository()
        repository.directoryItemsByPath[parentPath] = [item]
        repository.afterDelete = { [weak repository, parentPath] _ in
            repository?.directoryItemsByPath[parentPath] = [remainingItem]
        }
        repository.deleteFileErrorAfterRemoval = deleteError
        let deleter = RemoteFileDeleter(fileRepository: repository)
        let target = RemoteFileDeletionTarget(path: item.path, name: item.name, fileSize: nil, fileId: nil)

        do {
            let outcome = try await deleter.delete(target)
            #expect(outcome.isConfirmedGone)
            #expect(outcome.deletedBytes == fileSize)
            #expect(repository.listedPaths == [parentPath, parentPath])
        } catch {
            Issue.record("再取得した一覧から対象が消えていれば成功を返すはずが、エラーを返した。\(error)")
        }
    }

    @Test("削除のエラー後も対象が一覧にあれば、もとの削除エラーを返す")
    func delete_errorWithItemRemaining_propagatesDeleteError() async {
        let item = makeVideo(named: "sample.mp4")
        let repository = MockFileRepository()
        repository.directoryItemsByPath[parentPath] = [item]
        repository.beforeDelete = { [deleteError] in throw deleteError }
        let deleter = RemoteFileDeleter(fileRepository: repository)

        await #expect(throws: deleteError) {
            try await deleter.delete(RemoteFileDeletionTarget(item: item))
        }
    }

    @Test("削除のエラー後に一覧を取得できなければ、もとの削除エラーを返す")
    func delete_errorWithRelistFailure_propagatesDeleteError() async {
        let item = makeVideo(named: "sample.mp4")
        let repository = MockFileRepository()
        repository.directoryItemsByPath[parentPath] = [item]
        repository.beforeDelete = { [weak repository, parentPath, deleteError] in
            repository?.failingListPaths.insert(parentPath)
            throw deleteError
        }
        let deleter = RemoteFileDeleter(fileRepository: repository)

        await #expect(throws: deleteError) {
            try await deleter.delete(RemoteFileDeletionTarget(item: item))
        }
    }

    private func makeVideo(named name: String) -> DirectoryItem {
        DirectoryItem(
            name: name,
            path: "\(parentPath)/\(name)",
            itemType: .video,
            size: fileSize,
            modifiedAt: nil,
            createdAt: nil
        )
    }
}
