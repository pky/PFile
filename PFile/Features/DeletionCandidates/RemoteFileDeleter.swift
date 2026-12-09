import Foundation

struct RemoteFileDeletionTarget: Equatable {
    let path: String
    let name: String
    let fileSize: Int64?
    let fileId: UInt64?
}

extension RemoteFileDeletionTarget {
    init(item: DirectoryItem) {
        self.init(path: item.path, name: item.name, fileSize: item.size, fileId: item.fileId)
    }
}

enum RemoteFileDeletionError: LocalizedError, Equatable {
    case emptyName, ambiguousName, missingItem, fileIdMismatch, directory, sizeMismatch

    var errorDescription: String? {
        switch self {
        case .emptyName: "ファイル名がないため削除できません。"
        case .ambiguousName: "正規化すると同じ名前のファイルが複数あるため削除できません。"
        case .missingItem: "親ディレクトリの一覧に対象のファイルがありません。"
        case .fileIdMismatch: "一覧を読み込んだあとにファイルが変わっています。"
        case .directory: "対象がディレクトリに変わっています。"
        case .sizeMismatch: "一覧を読み込んだあとにファイルサイズが変わっています。"
        }
    }
}

@MainActor
struct RemoteFileDeleter {
    let fileRepository: any FileRepository

    /// 親ディレクトリを読み直して照合し、一致したときだけ削除する。
    func delete(_ target: RemoteFileDeletionTarget) async throws {
        try Task.checkCancellation()
        let parent = (target.path as NSString).deletingLastPathComponent
        let parentPath = parent.isEmpty ? "/" : parent
        let items = try await fileRepository.listDirectory(at: parentPath)
        try validateDeletion(target, items: items)
        try Task.checkCancellation()
        try await fileRepository.deleteFile(inDirectory: parentPath, rawName: target.name)
    }

    private func validateDeletion(_ target: RemoteFileDeletionTarget, items: [DirectoryItem]) throws {
        guard !target.name.isEmpty else { throw RemoteFileDeletionError.emptyName }
        let normalizedName = target.name.precomposedStringWithCanonicalMapping
        let matchingItems = items.filter {
            $0.name.precomposedStringWithCanonicalMapping == normalizedName
        }
        guard matchingItems.count <= 1 else { throw RemoteFileDeletionError.ambiguousName }
        guard let item = matchingItems.first,
              item.name.unicodeScalars.elementsEqual(target.name.unicodeScalars),
              item.path.unicodeScalars.elementsEqual(target.path.unicodeScalars) else {
            throw RemoteFileDeletionError.missingItem
        }
        if let fileId = target.fileId, fileId != 0, let currentFileId = item.fileId, currentFileId != 0, fileId != currentFileId {
            throw RemoteFileDeletionError.fileIdMismatch
        }
        guard !item.isDirectory else { throw RemoteFileDeletionError.directory }
        if let fileSize = target.fileSize, let currentSize = item.size, fileSize != currentSize {
            throw RemoteFileDeletionError.sizeMismatch
        }
    }
}
