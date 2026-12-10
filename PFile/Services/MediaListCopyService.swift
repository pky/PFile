import Foundation
import SwiftData

@MainActor
struct MediaListCopyService {
    struct Result {
        let addedCount: Int
        let fallbackAddedCount: Int
        let notFoundCount: Int
        let notFoundNames: [String]
    }

    private enum CopyError: Error {
        case targetConnectionChanged
    }

    private struct TargetConnectionSettings: Equatable {
        let host: String?
        let port: Int?
        let username: String?
        let serviceType: ServiceType
        let startPathBytes: Data
        let keychainIdentifier: String
        let shareName: String?

        init(_ connection: RemoteConnection, shareName: String?) {
            host = connection.host
            port = connection.port
            username = connection.username
            serviceType = connection.serviceType
            startPathBytes = Data(connection.startPath.utf8)
            keychainIdentifier = connection.keychainIdentifier
            self.shareName = shareName
        }
    }

    private let repository: any MediaListRepository
    private let fileRepositoryFactory: (RemoteConnection) throws -> any FileRepository
    private let targetShareName: (RemoteConnection) -> String?

    init(
        repository: any MediaListRepository,
        fileRepositoryFactory: @escaping (RemoteConnection) throws -> any FileRepository,
        targetShareName: @escaping (RemoteConnection) -> String? = { _ in nil }
    ) {
        self.repository = repository
        self.fileRepositoryFactory = fileRepositoryFactory
        self.targetShareName = targetShareName
    }

    func copy(list: MediaList, from source: RemoteConnection, to target: RemoteConnection) async throws -> Result {
        let listName = list.name
        let sourceRoot = source.startPath
        let targetRoot = target.startPath
        let targetSettings = TargetConnectionSettings(target, shareName: targetShareName(target))
        let targetWasStored = target.modelContext != nil
        let targetScope = ContentSource.remote(target.id).id
        let files = try await repository.fetchFiles(in: list)
            .sorted { $0.addedAt < $1.addedAt }
            .map { (path: $0.path, name: $0.name, size: $0.fileSize) }

        try Task.checkCancellation()
        let targetRepository = try fileRepositoryFactory(target)
        let rootItems = try await targetRepository.listDirectory(at: targetRoot)
        var listings = DirectoryListings(repository: targetRepository, itemsByPath: [targetSettings.startPathBytes: rootItems])

        var pathMatches: [DirectoryItem?] = []
        var fallbackKeys = Set<NameAndSize>()
        for file in files {
            let relativePath = sourceRoot != "/" && file.path.hasPrefix(sourceRoot + "/")
                ? String(file.path.dropFirst(sourceRoot.count))
                : file.path
            let targetPath = targetRoot == "/" ? relativePath : targetRoot + relativePath
            let parent = (targetPath as NSString).deletingLastPathComponent
            let items = try await listings.items(at: parent)
            let sameName = items.filter { $0.isMedia && $0.name == file.name }
            let exactPath = sameName.first { $0.path.utf8.elementsEqual(targetPath.utf8) }
            let match = exactPath ?? (sameName.count == 1 ? sameName.first : nil)
            pathMatches.append(match)
            if match == nil, let size = file.size {
                fallbackKeys.insert(NameAndSize(name: file.name, size: size))
            }
        }

        let fallbackMatches = try await listings.findCandidates(from: targetRoot, matching: fallbackKeys)
        var selectedItems: [DirectoryItem] = []
        var selectedIdentities = Set<FileIdentity>()
        var fallbackIdentities = Set<FileIdentity>()
        var notFoundNames: [String] = []
        for (file, pathMatch) in zip(files, pathMatches) {
            let candidates = file.size.flatMap { fallbackMatches[NameAndSize(name: file.name, size: $0)] }
            let match = pathMatch ?? (candidates?.count == 1 ? candidates?.first : nil)
            guard let match else {
                notFoundNames.append(file.name)
                continue
            }
            let identity = FileIdentity(path: match.path, fileID: match.fileId)
            if selectedIdentities.insert(identity).inserted {
                selectedItems.append(match)
                if pathMatch == nil { fallbackIdentities.insert(identity) }
            }
        }

        try Task.checkCancellation()
        var added: [MediaFile] = []
        if !selectedItems.isEmpty {
            let lists = try await repository.fetchLists(in: targetScope)
            try Task.checkCancellation()
            if (targetWasStored && (target.isDeleted || target.modelContext == nil))
                || TargetConnectionSettings(target, shareName: targetShareName(target)) != targetSettings {
                throw CopyError.targetConnectionChanged
            }
            let existing = lists.first { $0.name == listName }
            let targetList: MediaList
            if let existing {
                targetList = existing
            } else {
                let cleanContext = list.modelContext.flatMap { $0.hasChanges ? nil : $0 }
                do {
                    targetList = try await repository.createList(name: listName, scopeID: targetScope)
                } catch {
                    cleanContext?.rollback()
                    throw error
                }
            }
            let previousIDs = Set(targetList.items.map(\.id))
            try await addItems(selectedItems, to: targetList, scope: targetScope, created: existing == nil)
            added = targetList.items.filter { !previousIDs.contains($0.id) }
        }
        return Result(
            addedCount: added.count,
            fallbackAddedCount: added.filter {
                fallbackIdentities.contains(FileIdentity(path: $0.path, fileID: $0.fileId))
                    || fallbackIdentities.contains(.path(Data($0.path.utf8)))
            }.count,
            notFoundCount: notFoundNames.count,
            notFoundNames: Array(notFoundNames.prefix(10))
        )
    }

    private func addItems(_ items: [DirectoryItem], to list: MediaList, scope: String, created: Bool) async throws {
        // コピー前からの未保存変更をロールバックに巻き込まない。
        let cleanContext = list.modelContext.flatMap { $0.hasChanges ? nil : $0 }
        do {
            try Task.checkCancellation()
            try await repository.addItems(items, sourceID: scope, to: list)
        } catch {
            cleanContext?.rollback()
            if created {
                do {
                    try await repository.deleteList(list)
                } catch {
                    cleanContext?.rollback()
                }
            }
            throw error
        }
    }

    private struct NameAndSize: Hashable {
        let name: String
        let size: Int64
    }

    private enum FileIdentity: Hashable {
        case inode(UInt64)
        case path(Data)

        init(path: String, fileID: UInt64?) {
            if let fileID, fileID > 0 {
                self = .inode(fileID)
            } else {
                self = .path(Data(path.utf8))
            }
        }
    }

    private struct DirectoryListings {
        let repository: any FileRepository
        var itemsByPath: [Data: [DirectoryItem]]

        mutating func items(at path: String) async throws -> [DirectoryItem] {
            try Task.checkCancellation()
            let pathBytes = Data(path.utf8)
            if let cached = itemsByPath[pathBytes] { return cached }
            let items: [DirectoryItem]
            do {
                items = try await repository.listDirectory(at: path)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                items = []
            }
            itemsByPath[pathBytes] = items
            return items
        }

        mutating func findCandidates(
            from root: String, matching keys: Set<NameAndSize>
        ) async throws -> [NameAndSize: [DirectoryItem]] {
            let excludedPrefixes = ["#", "@", "$"]
            guard !keys.isEmpty else { return [:] }
            var candidates: [NameAndSize: [DirectoryItem]] = [:]
            var directories = [root]
            var visited = Set<Data>()
            while let directory = directories.popLast() {
                guard visited.insert(Data(directory.utf8)).inserted else { continue }
                for item in try await items(at: directory) {
                    if item.isDirectory {
                        guard !excludedPrefixes.contains(where: item.name.hasPrefix) else { continue }
                        directories.append(item.path)
                    } else if item.isMedia, let size = item.size {
                        let key = NameAndSize(name: item.name, size: size)
                        if keys.contains(key) {
                            candidates[key, default: []].append(item)
                        }
                    }
                }
            }
            return candidates
        }
    }
}
