import Foundation
import SwiftData
import XCTest
@testable import PFile

final class MediaListCopyHeadlessE2ETests: XCTestCase {
    @MainActor
    func test開始パスの読み取りに失敗した後で再試行してNAS間コピーを完了する() async throws {
        let schema = Schema([MediaList.self, MediaFile.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        XCTAssertTrue(configuration.isStoredInMemoryOnly)
        let container = try ModelContainer(for: schema, configurations: configuration)
        let context = container.mainContext
        let repository = MediaListRepositoryImpl(context: context)
        let source = RemoteConnection(displayName: "NAS A", serviceType: .smb, startPath: "/original")
        let target = RemoteConnection(displayName: "NAS B", serviceType: .smb, startPath: "/backup")
        let sourceScope = ContentSource.remote(source.id).id
        let targetScope = ContentSource.remote(target.id).id
        let list = try await repository.createList(name: "お気に入り", scopeID: sourceScope)
        let sourceItems = [
            video("/original/films/caf\u{00E9}.mp4", size: 100, id: 1),
            video("/original/removed/moved.mp4", size: 200, id: 2),
            video("/original/films/s\u{00E9}cond.mp4", size: 300, id: 3),
            video("/original/removed/ambiguous.mp4", size: 400, id: 4),
            video("/original/removed/missing.mp4", size: 500, id: 5),
            video("/original/removed/unknown.mp4", size: nil, id: 6),
            video("/original-other/archived.mp4", size: 600, id: 7),
        ]
        try await repository.addItems(sourceItems, sourceID: sourceScope, to: list)
        let files = try await repository.fetchFiles(in: list)
        let sourceOrder = [2, 1, 3, 7, 4, 5, 6] as [UInt64]
        for (index, id) in sourceOrder.enumerated() {
            let file = try XCTUnwrap(files.first { $0.fileId == id })
            file.addedAt = Date(timeIntervalSince1970: Double(index))
        }
        try context.save()

        let samePath = video("/backup/films/cafe\u{0301}.mp4", size: 101, id: 101)
        let moved = video("/backup/archive/moved.mp4", size: 200, id: 102)
        let second = video("/backup/films/s\u{00E9}cond.mp4", size: 300, id: 103)
        let outsideStartPath = video("/backup/original-other/archived.mp4", size: 600, id: 107)
        let targetFiles = MockFileRepository()
        targetFiles.directoryItemsByPath = [
            "/backup": [
                directory("/backup/films"), directory("/backup/archive"),
                directory("/backup/duplicates"), directory("/backup/unreadable"),
                directory("/backup/original-other"),
                directory("/backup/#recycle"), directory("/backup/@eaDir"), directory("/backup/$RECYCLE.BIN"),
            ],
            "/backup/films": [
                samePath, video("/backup/films/se\u{0301}cond.mp4", size: 300, id: 206), second,
            ],
            "/backup/archive": [
                moved, video("/backup/archive/caf\u{00E9}.mp4", size: 100, id: 201),
                video("/backup/archive/ambiguous.mp4", size: 400, id: 202),
                video("/backup/archive/unknown.mp4", size: nil, id: 203),
                video("/backup/archive/missing.mp4", size: 501, id: 204),
            ],
            "/backup/duplicates": [
                video("/backup/duplicates/ambiguous.mp4", size: 400, id: 205),
            ],
            "/backup/original-other": [outsideStartPath],
            "/backup/#recycle": [
                video("/backup/#recycle/moved.mp4", size: 200, id: 301),
                video("/backup/#recycle/missing.mp4", size: 500, id: 302),
            ],
            "/backup/@eaDir": [],
            "/backup/$RECYCLE.BIN": [],
        ]
        targetFiles.failingListPaths = [target.startPath, "/backup/removed", "/backup/unreadable"]
        let service = MediaListCopyService(repository: repository, fileRepositoryFactory: { connection in
            XCTAssertEqual(connection.id, target.id)
            return targetFiles
        })

        await assertCopyFails(service, list: list, source: source, target: target)
        let listsAfterFailure = try await repository.fetchLists(in: targetScope)
        XCTAssertTrue(listsAfterFailure.isEmpty)

        targetFiles.failingListPaths.remove(target.startPath)
        targetFiles.listedPaths.removeAll()
        let result = try await service.copy(list: list, from: source, to: target)
        XCTAssertEqual(result.addedCount, 4)
        XCTAssertEqual(result.fallbackAddedCount, 1)
        XCTAssertEqual(result.notFoundCount, 3)
        XCTAssertEqual(result.notFoundNames, ["ambiguous.mp4", "missing.mp4", "unknown.mp4"])
        for path in [target.startPath, "/backup/films", "/backup/removed", "/backup/archive"] {
            XCTAssertEqual(targetFiles.listedPaths.filter { $0 == path }.count, 1)
        }
        for path in ["/backup/#recycle", "/backup/@eaDir", "/backup/$RECYCLE.BIN"] {
            XCTAssertFalse(targetFiles.listedPaths.contains(path))
        }

        let savedRepository = MediaListRepositoryImpl(context: ModelContext(container))
        let targetLists = try await savedRepository.fetchLists(in: targetScope)
        XCTAssertEqual(targetLists.count, 1)
        let copiedList = try XCTUnwrap(targetLists.first)
        XCTAssertEqual(copiedList.name, list.name)
        XCTAssertEqual(copiedList.scopeID, targetScope)
        XCTAssertNotEqual(copiedList.id, list.id)
        let copiedFiles = try await savedRepository.fetchFiles(in: copiedList)
        let expected = [moved, samePath, second, outsideStartPath]
        XCTAssertEqual(copiedFiles.map { Array($0.path.utf8) }, expected.map { Array($0.path.utf8) })
        XCTAssertEqual(copiedFiles.map(\.fileId), expected.map(\.fileId))
        XCTAssertEqual(copiedFiles.map(\.fileSize), expected.map(\.size))
        XCTAssertEqual(copiedFiles.map(\.sourceCreatedAt), expected.map(\.createdAt))
        XCTAssertEqual(copiedFiles.map(\.sourceModifiedAt), expected.map(\.modifiedAt))
        XCTAssertTrue(copiedFiles.allSatisfy { $0.sourceID == targetScope && $0.connectionId == target.id })

        let newMatch = video("/backup/archive/missing.mp4", size: 500, id: 204)
        targetFiles.directoryItemsByPath["/backup/archive"]?.removeAll { $0.path == newMatch.path }
        targetFiles.directoryItemsByPath["/backup/archive"]?.append(newMatch)
        targetFiles.failingListPaths.insert(target.startPath)
        await assertCopyFails(service, list: list, source: source, target: target)
        let listsAfterFailedMerge = try await repository.fetchLists(in: targetScope)
        XCTAssertEqual(listsAfterFailedMerge.map(\.id), [copiedList.id])
        let targetAfterFailure = try XCTUnwrap(listsAfterFailedMerge.first)
        let filesAfterFailedMerge = try await repository.fetchFiles(in: targetAfterFailure)
        XCTAssertEqual(filesAfterFailedMerge.map(\.id), copiedFiles.map(\.id))

        targetFiles.failingListPaths.remove(target.startPath)
        let merge = try await service.copy(list: list, from: source, to: target)
        XCTAssertEqual(merge.addedCount, 1)
        XCTAssertEqual(merge.fallbackAddedCount, 1)
        XCTAssertEqual(merge.notFoundCount, 2)
        let listsAfterMerge = try await repository.fetchLists(in: targetScope)
        XCTAssertEqual(listsAfterMerge.map(\.id), [copiedList.id])
        let updatedList = try XCTUnwrap(listsAfterMerge.first)
        let updatedFiles = try await repository.fetchFiles(in: updatedList)
        XCTAssertEqual(updatedFiles.map(\.path), (expected + [newMatch]).map(\.path))
        let originalFiles = try await repository.fetchFiles(in: list)
        XCTAssertEqual(originalFiles.map(\.fileId), sourceOrder.map(Optional.some))
        XCTAssertTrue(originalFiles.allSatisfy { $0.sourceID == sourceScope })
    }

    @MainActor
    func test走査中にコピー先の接続設定が変わると保存せず失敗する() async throws {
        let schema = Schema([MediaList.self, MediaFile.self, RemoteConnection.self, WatchHistory.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        XCTAssertTrue(configuration.isStoredInMemoryOnly)
        let container = try ModelContainer(for: schema, configurations: configuration)
        let context = container.mainContext
        let repository = MediaListRepositoryImpl(context: context)
        let source = RemoteConnection(displayName: "NAS A", serviceType: .smb, startPath: "/original")
        let sourceScope = ContentSource.remote(source.id).id
        let list = try await repository.createList(name: "お気に入り", scopeID: sourceScope)
        try await repository.addItems([video("/original/clip.mp4", size: 100, id: 1)], sourceID: sourceScope, to: list)

        let edits: [(field: String, apply: (RemoteConnection) -> Void)] = [
            ("host", { $0.host = "replacement.example" }),
            ("port", { $0.port = 1445 }),
            ("username", { $0.username = "other-viewer" }),
            ("serviceType", { $0.serviceType = .sftp }),
            ("startPath", { $0.startPath = "/replacement" }),
            ("keychainIdentifier", { $0.keychainIdentifier = UUID().uuidString }),
        ]
        for (field, edit) in edits {
            let target = RemoteConnection(
                displayName: "NAS B", serviceType: .smb, host: "backup.example", port: 445,
                username: "viewer", startPath: "/backup"
            )
            context.insert(target)
            try context.save()
            let targetScope = ContentSource.remote(target.id).id
            let targetRoot = target.startPath
            let targetFiles = MockFileRepository()
            targetFiles.directoryItemsByPath = [targetRoot: [video("/backup/clip.mp4", size: 100, id: 101)]]
            let service = MediaListCopyService(repository: repository, fileRepositoryFactory: { _ in
                EditingFileRepository(repository: targetFiles, editConnection: {
                    edit(target)
                    do {
                        try context.save()
                    } catch {
                        XCTFail("\(field) の変更を保存できませんでした: \(error)")
                    }
                })
            })

            do {
                _ = try await service.copy(list: list, from: source, to: target)
                XCTFail("\(field) が変わった場合はコピーが失敗する必要があります")
            } catch {
                XCTAssertFalse(error is CancellationError, field)
            }
            XCTAssertTrue(targetFiles.listedPaths.contains(targetRoot), field)

            let savedRepository = MediaListRepositoryImpl(context: ModelContext(container))
            let targetLists = try await savedRepository.fetchLists(in: targetScope)
            let targetPaths = try await savedRepository.registeredPaths(for: targetScope)
            XCTAssertTrue(targetLists.isEmpty, "\(field) が変わった場合はコピー先にリストを保存しない")
            XCTAssertTrue(targetPaths.isEmpty, "\(field) が変わった場合はコピー先にファイルを保存しない")
        }
    }

    @MainActor
    func test走査中にコピー先のSMB共有名が変わると保存せず失敗する() async throws {
        let schema = Schema([MediaList.self, MediaFile.self, RemoteConnection.self, WatchHistory.self])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        XCTAssertTrue(configuration.isStoredInMemoryOnly)
        let container = try ModelContainer(for: schema, configurations: configuration)
        let context = container.mainContext
        let repository = MediaListRepositoryImpl(context: context)
        let source = RemoteConnection(displayName: "NAS A", serviceType: .smb, startPath: "/original")
        let target = RemoteConnection(displayName: "NAS B", serviceType: .smb, startPath: "/backup")
        context.insert(target)
        try context.save()
        let sourceScope = ContentSource.remote(source.id).id
        let targetScope = ContentSource.remote(target.id).id
        let list = try await repository.createList(name: "お気に入り", scopeID: sourceScope)
        try await repository.addItems([video("/original/clip.mp4", size: 100, id: 1)], sourceID: sourceScope, to: list)

        var shareName = "old-share"
        let targetFiles = MockFileRepository()
        targetFiles.directoryItemsByPath = [target.startPath: [video("/backup/clip.mp4", size: 100, id: 101)]]
        let service = MediaListCopyService(
            repository: repository,
            fileRepositoryFactory: { _ in
                EditingFileRepository(repository: targetFiles, editConnection: {
                    shareName = "new-share"
                })
            },
            targetShareName: { _ in shareName }
        )

        do {
            _ = try await service.copy(list: list, from: source, to: target)
            XCTFail("SMB共有名が変わった場合はコピーが失敗する必要があります")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
        XCTAssertTrue(targetFiles.listedPaths.contains(target.startPath))

        let savedRepository = MediaListRepositoryImpl(context: ModelContext(container))
        let targetLists = try await savedRepository.fetchLists(in: targetScope)
        let targetPaths = try await savedRepository.registeredPaths(for: targetScope)
        XCTAssertTrue(targetLists.isEmpty)
        XCTAssertTrue(targetPaths.isEmpty)
    }

    private struct EditingFileRepository: FileRepository {
        let repository: MockFileRepository
        let editConnection: @MainActor () -> Void

        func listDirectory(at path: String) async throws -> [DirectoryItem] {
            let items = try await repository.listDirectory(at: path)
            await editConnection()
            return items
        }

        func fileExists(at path: String) async throws -> Bool { throw TestError.mock }
        func download(from remotePath: String, to localURL: URL, progress: ((Double) -> Void)?) async throws { throw TestError.mock }
        func upload(from localURL: URL, to remotePath: String, progress: ((Double) -> Void)?) async throws { throw TestError.mock }
        func createDirectory(at path: String) async throws { throw TestError.mock }
        func delete(at path: String) async throws { throw TestError.mock }
        func deleteFile(inDirectory directoryPath: String, rawName: String) async throws { throw TestError.mock }
        func move(from sourcePath: String, to destinationPath: String) async throws { throw TestError.mock }
        func copy(from sourcePath: String, to destinationPath: String) async throws { throw TestError.mock }
        func rename(at path: String, to newName: String) async throws { throw TestError.mock }
    }

    @MainActor
    private func assertCopyFails(
        _ service: MediaListCopyService, list: MediaList, source: RemoteConnection, target: RemoteConnection,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await service.copy(list: list, from: source, to: target)
            XCTFail("開始パスの読み取りエラーを返す必要があります", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? TestError, .mock, file: file, line: line)
        }
    }

    private func video(_ path: String, size: Int64?, id: UInt64) -> DirectoryItem {
        DirectoryItem(
            name: (path as NSString).lastPathComponent, path: path, itemType: .video, size: size,
            modifiedAt: Date(timeIntervalSince1970: Double(id + 1)),
            createdAt: Date(timeIntervalSince1970: Double(id)), fileId: id
        )
    }

    private func directory(_ path: String) -> DirectoryItem {
        DirectoryItem(
            name: (path as NSString).lastPathComponent, path: path, itemType: .directory,
            size: nil, modifiedAt: nil, createdAt: nil
        )
    }
}
