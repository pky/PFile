import Foundation
import Observation

@Observable
@MainActor
final class DeletionMarkViewModel {
    private(set) var isMarked = false
    private(set) var errorMessage: String?

    private let connectionId: UUID
    private let locationKey: String?
    private let repository: any DeletionCandidateRepository
    private var currentPath: String?
    private var refreshID = UUID()
    private var togglingPath: String?

    init(connectionId: UUID, locationKey: String?, repository: any DeletionCandidateRepository) {
        self.connectionId = connectionId
        self.locationKey = locationKey
        self.repository = repository
    }

    func refresh(for item: DirectoryItem?) async {
        guard !Task.isCancelled else { return }
        let refreshID = UUID()
        self.refreshID = refreshID
        if currentPath != item?.path { isMarked = false }
        currentPath = item?.path
        errorMessage = nil

        guard let item, !item.isDirectory else {
            isMarked = false
            return
        }

        do {
            let marked = try await repository.contains(connectionId: connectionId, path: item.path)
            guard !Task.isCancelled, self.refreshID == refreshID, togglingPath != item.path else { return }
            isMarked = marked
        } catch {
            guard !Task.isCancelled, self.refreshID == refreshID, togglingPath != item.path else { return }
            errorMessage = "削除候補の印を読み込めませんでした。"
        }
    }

    func toggle(_ item: DirectoryItem) async {
        guard !item.isDirectory, togglingPath == nil else { return }
        guard let locationKey else {
            errorMessage = "接続先を確かめられないため、印を付けられません。"
            return
        }
        currentPath = item.path
        togglingPath = item.path
        defer { togglingPath = nil }

        do {
            let marked = try await repository.contains(connectionId: connectionId, path: item.path)
            if marked {
                try await repository.remove(connectionId: connectionId, path: item.path)
            } else {
                try await repository.add(connectionId: connectionId, locationKey: locationKey, item: item)
            }

            guard currentPath == item.path else { return }
            refreshID = UUID()
            isMarked = !marked
            errorMessage = nil
        } catch {
            guard currentPath == item.path else { return }
            errorMessage = "削除候補の印を変更できませんでした。"
        }
    }
}
