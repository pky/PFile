@testable import PFile
import Foundation

final class MockFileRepository: FileRepository {

    var items: [DirectoryItem] = []
    var directoryItemsByPath: [String: [DirectoryItem]] = [:]
    var shouldThrow = false
    var listedPaths: [String] = []
    var failingListPaths: Set<String> = []
    var deletedPaths: [String] = []
    var deletedRawNames: [String] = []
    var deletedDirectories: [String] = []
    var deletedAtPathCalls: [String] = []
    var failingDeletePaths: Set<String> = []
    var beforeDelete: (@MainActor () async throws -> Void)?
    var afterDelete: (@MainActor (String) -> Void)?
    var deleteFileErrorAfterRemoval: (any Error)?

    func listDirectory(at path: String) async throws -> [DirectoryItem] {
        if shouldThrow { throw TestError.mock }
        listedPaths.append(path)
        if failingListPaths.contains(path) { throw TestError.mock }
        return directoryItemsByPath[path] ?? items
    }

    func fileExists(at path: String) async throws -> Bool {
        if shouldThrow { throw TestError.mock }
        return items.contains { $0.path == path }
    }

    func download(from remotePath: String, to localURL: URL, progress: ((Double) -> Void)?) async throws {
        if shouldThrow { throw TestError.mock }
    }

    func upload(from localURL: URL, to remotePath: String, progress: ((Double) -> Void)?) async throws {
        if shouldThrow { throw TestError.mock }
    }

    func createDirectory(at path: String) async throws {
        if shouldThrow { throw TestError.mock }
    }

    func delete(at path: String) async throws {
        deletedAtPathCalls.append(path)
        try await removeItem(at: path)
        if let afterDelete { await afterDelete(path) }
    }

    func deleteFile(inDirectory directoryPath: String, rawName: String) async throws {
        deletedDirectories.append(directoryPath)
        deletedRawNames.append(rawName)
        let path = directoryPath == "/" ? "/" + rawName : directoryPath + "/" + rawName
        try await removeItem(at: path)
        deletedPaths.append(path)
        if let afterDelete { await afterDelete(path) }
        if let deleteFileErrorAfterRemoval { throw deleteFileErrorAfterRemoval }
    }

    private func removeItem(at path: String) async throws {
        if shouldThrow { throw TestError.mock }
        if failingDeletePaths.contains(path) { throw TestError.mock }
        if let beforeDelete { try await beforeDelete() }
        items.removeAll { $0.path == path }
        for directoryPath in Array(directoryItemsByPath.keys) {
            directoryItemsByPath[directoryPath]?.removeAll { $0.path == path }
        }
    }

    func move(from sourcePath: String, to destinationPath: String) async throws {
        if shouldThrow { throw TestError.mock }
    }

    func copy(from sourcePath: String, to destinationPath: String) async throws {
        if shouldThrow { throw TestError.mock }
    }

    func rename(at path: String, to newName: String) async throws {
        if shouldThrow { throw TestError.mock }
    }
}
