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
    case verificationFailed, stillPresent

    var errorDescription: String? {
        switch self {
        case .emptyName: "ファイル名がないため削除できません。"
        case .ambiguousName: "正規化すると同じ名前のファイルが複数あるため削除できません。"
        case .missingItem: "親ディレクトリの一覧に対象のファイルがありません。"
        case .fileIdMismatch: "一覧を読み込んだあとにファイルが変わっています。"
        case .directory: "対象がディレクトリに変わっています。"
        case .sizeMismatch: "一覧を読み込んだあとにファイルサイズが変わっています。"
        case .verificationFailed: "削除後に一覧を読み直せず、消えたかを確かめられませんでした。"
        case .stillPresent: "削除を実行しましたが、NASの一覧にまだ残っています。"
        }
    }
}

enum RemoteFileDeletionSummary {
    static func message(deletedCount: Int, totalBytes: Int64) -> String? {
        guard deletedCount != 0 else { return nil }
        if totalBytes > 0 {
            let size = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(deletedCount)件をNASから削除しました（合計 \(size)）。"
        }
        return "\(deletedCount)件をNASから削除しました。"
    }
}

@MainActor
struct RemoteFileDeleter {
    let fileRepository: any FileRepository

    /// 親ディレクトリの一覧で対象を照合し、削除後に同じ一覧から消えたことを確かめる。
    func delete(_ target: RemoteFileDeletionTarget) async throws {
        try Task.checkCancellation()
        let parent = (target.path as NSString).deletingLastPathComponent
        let parentPath = parent.isEmpty ? "/" : parent
        let items = try await fileRepository.listDirectory(at: parentPath)
        try validateDeletion(target, items: items)
        try Task.checkCancellation()
        try await fileRepository.deleteFile(inDirectory: parentPath, rawName: target.name)

        let remainingItems: [DirectoryItem]
        do {
            remainingItems = try await fileRepository.listDirectory(at: parentPath)
        } catch {
            throw RemoteFileDeletionError.verificationFailed
        }
        if remainingItems.contains(where: { $0.name.unicodeScalars.elementsEqual(target.name.unicodeScalars) }) {
            throw RemoteFileDeletionError.stillPresent
        }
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
