import Foundation
import UIKit

enum AutomaticThumbnailRetryPolicy {
    static let delays: [Duration] = [.seconds(3), .seconds(10), .seconds(30)]

    static func delay(forAttempt attempt: Int) -> Duration? {
        guard delays.indices.contains(attempt) else { return nil }
        return delays[attempt]
    }
}

@Observable
@MainActor
final class FileBrowserViewModel {

    var items: [DirectoryItem] = []
    var currentPath: String
    var isLoading = false
    var errorMessage: String?
    var sortKey: SortKey = .name
    var sortOrder: SortOrder = .ascending
    /// 取得済みサムネイル。変更が @Observable 経由で View に伝わる
    var thumbnails: [String: UIImage] = [:]

    // MARK: - 複数選択
    var isSelectMode = false
    var selectedPaths: Set<String> = []
    var isConfirmingSelectionDeletion = false
    private(set) var isDeletingSelection = false
    var selectionDeletionErrorMessage: String?
    var selectionDeletionResultMessage: String?

    // MARK: - フィルター
    var showUnregisteredOnly = false {
        didSet {
            UserDefaults.standard.set(showUnregisteredOnly, forKey: Self.showUnregisteredOnlyKey)
        }
    }
    var registeredPaths: Set<String> = []
    var registeredFileIds: Set<UInt64> = []

    // MARK: - フォルダ優先
    var foldersFirst = false {
        didSet {
            UserDefaults.standard.set(foldersFirst, forKey: Self.foldersFirstKey)
        }
    }

    var filteredItems: [DirectoryItem] {
        let baseItems: [DirectoryItem]
        if showUnregisteredOnly {
            baseItems = items.filter { $0.isDirectory || !isRegistered($0) }
        } else {
            baseItems = items
        }
        return baseItems
    }

    private let connection: RemoteConnection
    private let fileRepository: any FileRepository
    private let sortService = SortService()
    private let mediaThumbnailProvider: (any MediaThumbnailProviding)?
    private let thumbnailService: ThumbnailService?
    private let smbClientManager: SMBClientManager?
    private let mediaListRepository: (any MediaListRepository)?
    private let reconnectHandler: (() -> Void)?
    private var warmUpTask: Task<Void, Never>?
    private var thumbnailRetryTasks: [String: Task<Void, Never>] = [:]
    private var thumbnailRetryAttempts: [String: Int] = [:]
    private var thumbnailCacheObserver: ThumbnailCacheClearObserver?
    private var thumbnailUpdateObserver: ThumbnailUpdateObserver?
    private var isNetworkWorkSuspended = false

    private static let sortKeyDefaultsKey        = "FileBrowser.sortKey"
    private static let sortOrderDefaultsKey      = "FileBrowser.sortOrder"
    private static let showUnregisteredOnlyKey   = "FileBrowser.showUnregisteredOnly"
    private static let foldersFirstKey           = "FileBrowser.foldersFirst"

    var listRegistrationFileRepository: any FileRepository {
        fileRepository
    }

    var breadcrumbs: [String] {
        let base = connection.startPath == "/" ? "" : connection.startPath
        let relative = currentPath.hasPrefix(base) ? String(currentPath.dropFirst(base.count)) : currentPath
        return relative.split(separator: "/").map(String.init)
    }

    init(
        connection: RemoteConnection,
        fileRepository: any FileRepository,
        mediaThumbnailProvider: (any MediaThumbnailProviding)? = nil,
        thumbnailService: ThumbnailService? = nil,
        smbClientManager: SMBClientManager? = nil,
        mediaListRepository: (any MediaListRepository)? = nil,
        reconnectHandler: (() -> Void)? = nil,
        startPath: String? = nil
    ) {
        self.connection = connection
        self.fileRepository = fileRepository
        self.mediaThumbnailProvider = mediaThumbnailProvider
        self.thumbnailService = thumbnailService
        self.smbClientManager = smbClientManager
        self.mediaListRepository = mediaListRepository
        self.reconnectHandler = reconnectHandler ?? smbClientManager.map { manager in
            { manager.disconnect(for: connection.id) }
        }
        self.currentPath = startPath ?? connection.startPath
        self.thumbnailCacheObserver = ThumbnailCacheClearObserver { [weak self] in
            self?.thumbnails.removeAll()
        }
        self.thumbnailUpdateObserver = ThumbnailUpdateObserver { [weak self] key, image in
            guard let self, self.thumbnails[key] != nil else { return }
            self.thumbnails[key] = image
        }

        if let raw = UserDefaults.standard.string(forKey: Self.sortKeyDefaultsKey),
           let key = SortKey(rawValue: raw) { self.sortKey = key }
        if let raw = UserDefaults.standard.string(forKey: Self.sortOrderDefaultsKey),
           let order = SortOrder(rawValue: raw) { self.sortOrder = order }
        self.showUnregisteredOnly = UserDefaults.standard.bool(forKey: Self.showUnregisteredOnlyKey)
        self.foldersFirst = UserDefaults.standard.bool(forKey: Self.foldersFirstKey)
    }

    // MARK: - ディレクトリ操作

    func loadDirectory() async {
        let browseID = MediaDiagnostics.mediaID(
            sourceID: "remote:\(connection.id.uuidString)",
            path: currentPath
        )
        let interval = MediaDiagnostics.begin("DirectoryLoad", mediaID: browseID)
        let startedAt = CFAbsoluteTimeGetCurrent()
        isNetworkWorkSuspended = false
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await fileRepository.listDirectory(at: currentPath)
            items = sortService.sort(fetched, by: sortKey, order: sortOrder, foldersFirst: foldersFirst)
            errorMessage = nil
            let elapsedMilliseconds = Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
            MediaDiagnostics.performance(
                "event=directory_loaded sourceID=\(browseID) count=\(items.count) elapsedMs=\(elapsedMilliseconds)"
            )
            MediaDiagnostics.end(interval, mediaID: browseID, result: "count=\(items.count)")
            startVideoFileWarmUp()
        } catch {
            items = []
            errorMessage = error.localizedDescription
            MediaDiagnostics.performance(
                "event=directory_failed sourceID=\(browseID) \(MediaDiagnostics.errorCode(error))"
            )
            MediaDiagnostics.end(interval, mediaID: browseID, result: "failed")
        }
    }

    func navigate(to item: DirectoryItem) async {
        guard item.isDirectory else { return }
        currentPath = item.path
        await loadDirectory()
    }

    func reconnect() async {
        reconnectHandler?()
        await loadDirectory()
    }

    @discardableResult
    func refreshConnectionIfNeeded(forceReconnect: Bool = false) async -> Bool {
        if forceReconnect {
            reconnectHandler?()
        }
        await loadDirectory()
        return errorMessage == nil
    }

    func prepareForBackground() {
        isNetworkWorkSuspended = true
        warmUpTask?.cancel()
        warmUpTask = nil
        thumbnailRetryTasks.values.forEach { $0.cancel() }
        thumbnailRetryTasks.removeAll()
        reconnectHandler?()
    }

    /// タブへ戻ったとき、表示セルのサムネイル生成を再開可能にする。
    func resumeNetworkWork() {
        guard isNetworkWorkSuspended else { return }
        isNetworkWorkSuspended = false
        startVideoFileWarmUp()
    }

    func applySortChange() async {
        UserDefaults.standard.set(sortKey.rawValue, forKey: Self.sortKeyDefaultsKey)
        UserDefaults.standard.set(sortOrder.rawValue, forKey: Self.sortOrderDefaultsKey)
        items = sortService.sort(items, by: sortKey, order: sortOrder, foldersFirst: foldersFirst)
    }

    // MARK: - サムネイル

    /// メモリキャッシュから取得済みサムネイルを返す
    func thumbnail(for item: DirectoryItem) -> UIImage? {
        thumbnails[cacheKey(for: item)]
    }

    /// サムネイルを非同期でロードし thumbnails に反映する
    func loadThumbnail(for item: DirectoryItem) async {
        guard !Task.isCancelled else { return }
        let key = cacheKey(for: item)

        // すでに取得済みならスキップ
        if thumbnails[key] != nil { return }

        if let mediaThumbnailProvider,
           let cached = mediaThumbnailProvider.thumbnail(for: .remote(connection.id), item: item) {
            thumbnails[key] = cached
            clearThumbnailRetry(for: key)
            return
        }

        guard !isNetworkWorkSuspended else { return }

        if let mediaThumbnailProvider,
           let image = await mediaThumbnailProvider.loadThumbnail(
            for: .remote(connection.id),
            item: item,
           connection: connection
           ) {
            guard !Task.isCancelled, !isNetworkWorkSuspended else { return }
            thumbnails[key] = image
            clearThumbnailRetry(for: key)
            return
        }

        // Provider が存在する場合は同じ ThumbnailService を再度呼ばない。
        if mediaThumbnailProvider != nil {
            scheduleThumbnailRetry(for: item, key: key)
            return
        }

        guard item.isVideo,
              let thumbnailService,
              let smbClientManager else { return }

        if let cached = thumbnailService.thumbnail(for: key) {
            thumbnails[key] = cached
            return
        }

        if let image = await thumbnailService.generateVideoThumbnail(
            for: item,
            connection: connection,
            smbClientManager: smbClientManager
        ) {
            guard !Task.isCancelled, !isNetworkWorkSuspended else { return }
            thumbnails[key] = image
            clearThumbnailRetry(for: key)
        } else {
            scheduleThumbnailRetry(for: item, key: key)
        }
    }

    /// 指定した動画1本から、ユーザーが選べるサムネイル候補を生成する。
    func generateThumbnailChoices(
        for item: DirectoryItem,
        progress: @escaping ThumbnailChoiceProgressHandler = { _, _ in }
    ) async -> [UIImage] {
        guard item.isVideo,
              !isNetworkWorkSuspended,
              let thumbnailService,
              let smbClientManager else { return [] }
        return await thumbnailService.generateVideoThumbnailChoices(
            for: item,
            connection: connection,
            smbClientManager: smbClientManager,
            progress: progress
        )
    }

    func generateThumbnailPreview(for item: DirectoryItem, position: Float) async -> UIImage? {
        guard item.isVideo,
              !isNetworkWorkSuspended,
              let thumbnailService,
              let smbClientManager else { return nil }
        return await thumbnailService.generateVideoThumbnailPreview(
            for: item,
            connection: connection,
            smbClientManager: smbClientManager,
            position: position
        )
    }

    /// 選択した画像を共有キャッシュと現在の表示へ反映する。
    func selectThumbnail(_ image: UIImage, for item: DirectoryItem) {
        let key = cacheKey(for: item)
        thumbnails[key] = thumbnailService?.store(image, for: key) ?? image
        clearThumbnailRetry(for: key)
    }

    private func scheduleThumbnailRetry(for item: DirectoryItem, key: String) {
        guard !isNetworkWorkSuspended,
              thumbnailRetryTasks[key] == nil else { return }
        let attempt = thumbnailRetryAttempts[key, default: 0]
        guard let delay = AutomaticThumbnailRetryPolicy.delay(forAttempt: attempt) else { return }
        thumbnailRetryAttempts[key] = attempt + 1
        thumbnailRetryTasks[key] = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.thumbnailRetryTasks.removeValue(forKey: key)
            await self.loadThumbnail(for: item)
        }
    }

    private func clearThumbnailRetry(for key: String) {
        thumbnailRetryTasks[key]?.cancel()
        thumbnailRetryTasks.removeValue(forKey: key)
        thumbnailRetryAttempts.removeValue(forKey: key)
    }

    private func startVideoFileWarmUp() {
        warmUpTask?.cancel()
        warmUpTask = nil
        guard !isNetworkWorkSuspended,
              let smbClientManager else { return }

        warmUpTask = Task {
            let browseID = MediaDiagnostics.mediaID(
                sourceID: "remote:\(connection.id.uuidString)",
                path: currentPath
            )
            let interval = MediaDiagnostics.begin("SMBWarmUp", mediaID: browseID)
            let startedAt = CFAbsoluteTimeGetCurrent()
            defer {
                let result = Task.isCancelled ? "cancelled" : "completed"
                MediaDiagnostics.performance(
                    "event=warmup_end sourceID=\(browseID) result=\(result) elapsedMs=\(Int((CFAbsoluteTimeGetCurrent() - startedAt) * 1000))"
                )
                MediaDiagnostics.end(interval, mediaID: browseID, result: result)
            }
            if let target = SMBWarmUpPlanner.preferredItem(in: items) {
                try? await smbClientManager.warmUpFile(for: connection, at: target.path, fileSize: target.size)
                return
            }

            try? await smbClientManager.warmUpDirectoryFile(for: connection, at: currentPath)
        }
    }

    private func cacheKey(for item: DirectoryItem) -> String {
        mediaThumbnailProvider?.cacheKey(source: .remote(connection.id), item: item)
            ?? "\(connection.id.uuidString)/\(item.path)"
    }

    // MARK: - 選択モード

    func toggleSelectMode() {
        isSelectMode.toggle()
        if !isSelectMode { selectedPaths.removeAll() }
    }

    func toggleSelection(for item: DirectoryItem) {
        if selectedPaths.contains(item.path) {
            selectedPaths.remove(item.path)
        } else {
            selectedPaths.insert(item.path)
        }
    }

    func clearSelection() {
        selectedPaths.removeAll()
    }

    var selectedItems: [DirectoryItem] {
        items.filter { selectedPaths.contains($0.path) }
    }

    var deletableSelectedItems: [DirectoryItem] {
        selectedItems.filter { !$0.isDirectory }
    }

    func requestSelectionDeletion() {
        guard !deletableSelectedItems.isEmpty, !isDeletingSelection else { return }
        isConfirmingSelectionDeletion = true
    }

    func cancelSelectionDeletion() {
        isConfirmingSelectionDeletion = false
    }

    func confirmSelectionDeletion(using deletionRepository: (any FileRepository)?) async {
        guard isConfirmingSelectionDeletion, !isDeletingSelection else { return }
        isConfirmingSelectionDeletion = false
        isDeletingSelection = true
        defer { isDeletingSelection = false }
        selectionDeletionResultMessage = nil

        let deletionTargets = deletableSelectedItems.map(RemoteFileDeletionTarget.init(item:))
        var deletedCount = 0
        var totalBytes: Int64 = 0
        var failureCount = 0
        var firstFailureReason: String?
        var unconfirmedCount = 0

        if let deletionRepository {
            let deleter = RemoteFileDeleter(fileRepository: deletionRepository)
            for target in deletionTargets {
                do {
                    let outcome = try await deleter.delete(target)
                    selectedPaths.remove(target.path)
                    if outcome.isConfirmedGone {
                        deletedCount += 1
                        totalBytes += outcome.deletedBytes
                    } else {
                        unconfirmedCount += 1
                    }
                } catch {
                    failureCount += 1
                    firstFailureReason = firstFailureReason ?? error.localizedDescription
                }
            }
        } else if !deletionTargets.isEmpty {
            failureCount = deletionTargets.count
            firstFailureReason = "接続先を確認できないため削除できません。"
        }

        await loadDirectory()
        let messages = [
            firstFailureReason.map { "\(failureCount)件を削除できませんでした。\($0)" },
            RemoteFileDeletionSummary.unconfirmedMessage(count: unconfirmedCount)
        ].compactMap { $0 }
        selectionDeletionErrorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n")
        selectionDeletionResultMessage = RemoteFileDeletionSummary.message(deletedCount: deletedCount, totalBytes: totalBytes)
    }

    // MARK: - フィルター

    func loadRegisteredPaths() async {
        guard let mediaListRepository else { return }
        do {
            let refs = try await mediaListRepository.registeredReferences(for: connection.id)
            registeredPaths = Set(refs.map(\.path))
            registeredFileIds = Set(refs.compactMap(\.fileId))
        } catch {
            // フィルター取得失敗は無視
        }
    }

    private func isRegistered(_ item: DirectoryItem) -> Bool {
        if registeredPaths.contains(item.path) {
            return true
        }
        if let fileId = item.fileId, fileId > 0, registeredFileIds.contains(fileId) {
            return true
        }
        return false
    }

}
