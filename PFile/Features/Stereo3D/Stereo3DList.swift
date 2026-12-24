import Foundation
import Observation
import simd
import UIKit

@MainActor
@Observable
final class Stereo3DList {
    struct Playback {
        let item: DirectoryItem
        let connection: RemoteConnection
        let startPosition: Double
        let resumesPlayback: Bool

        var location: VideoLocation { VideoLocation(connectionID: connection.id, path: item.path) }
    }

    struct VideoLocation: Hashable {
        let connectionID: UUID
        let path: String
    }

    struct Video {
        let item: DirectoryItem
        var thumbnail: (@MainActor () -> UIImage?)?
        var loadThumbnail: (@MainActor () async -> Void)?
        let resolve: @MainActor () async -> Playback
    }

    struct Selection {
        let videos: [Video]
        let index: Int
        let folderPath: String?

        var video: Video { videos[index] }

        func offset(by amount: Int) -> Selection? {
            let next = index + amount
            guard videos.indices.contains(next) else { return nil }
            return Selection(videos: videos, index: next, folderPath: folderPath)
        }
    }

    struct Folder {
        let path: String
        let items: [DirectoryItem]
    }

    enum Action {
        case play(Selection)
        case resumeVideo
        case exit
    }

    let gesture = HeadGestureMenu()
    private static let pageSize = 6

    private let connection: RemoteConnection?
    private let rootPath: String?
    private let initialFolder: Folder?
    private let history: [Video]
    private let makeBrowser: ((String) -> FileBrowserViewModel?)?
    private let resolveVideo: (@MainActor (DirectoryItem) async -> Playback)?
    private let thumbnailProvider: (any MediaThumbnailProviding)?

    private(set) var folderPath: String?
    private(set) var page = 0
    private(set) var isLoading = false
    private(set) var loadFailed = false
    private(set) var waitsForMenuAfterBackground = false
    private var items: [DirectoryItem]
    private var lastPlayed: Selection?
    private var browsers: [String: FileBrowserViewModel] = [:]
    private var pageThumbnails: [UUID: UIImage] = [:]
    @ObservationIgnored private var pendingBrowser: FileBrowserViewModel?
    @ObservationIgnored private(set) var folderLoadTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var isVisible = false

    init(
        connection: RemoteConnection,
        initialFolder: Folder,
        makeBrowser: @escaping (String) -> FileBrowserViewModel?,
        thumbnailProvider: (any MediaThumbnailProviding)? = nil,
        resolveVideo: @escaping @MainActor (DirectoryItem) async -> Playback
    ) {
        self.connection = connection
        self.initialFolder = initialFolder
        rootPath = connection.startPath
        folderPath = initialFolder.path
        items = Self.playableItems(initialFolder.items)
        history = []
        self.makeBrowser = makeBrowser
        self.thumbnailProvider = thumbnailProvider
        self.resolveVideo = resolveVideo
        browsers[initialFolder.path] = makeBrowser(initialFolder.path)
    }

    init(history: [Video]) {
        self.history = history
        items = history.map(\.item)
        connection = nil
        rootPath = nil
        initialFolder = nil
        makeBrowser = nil
        resolveVideo = nil
        thumbnailProvider = nil
    }

    static func supports(_ name: String) -> Bool {
        ["mp4", "m4v", "mov"].contains((name as NSString).pathExtension.lowercased())
    }

    static func playableItems(_ items: [DirectoryItem]) -> [DirectoryItem] {
        items.filter { $0.isDirectory || ($0.isVideo && supports($0.name)) }
    }

    var folderName: String {
        guard let folderPath else { return "再生履歴" }
        if folderPath == "/" { return connection?.displayName ?? "/" }
        return (folderPath as NSString).lastPathComponent
    }

    var pageItems: [DirectoryItem] {
        Array(items.dropFirst(page * Self.pageSize).prefix(Self.pageSize))
    }

    var pageCount: Int {
        max(1, (items.count + Self.pageSize - 1) / Self.pageSize)
    }

    private var parentPath: String? {
        guard let rootPath, let folderPath, folderPath != rootPath else { return nil }
        let parent = (folderPath as NSString).deletingLastPathComponent
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        return parent == rootPath || parent.hasPrefix(prefix) ? parent : nil
    }

    private var browser: FileBrowserViewModel? {
        folderPath.flatMap { browsers[$0] }
    }

    private var videos: [Video] {
        guard let resolveVideo else { return history }
        return items.filter(\.isVideo).map { item in
            Video(item: item) { await resolveVideo(item) }
        }
    }

    func selection(for item: DirectoryItem) -> Selection? {
        let videos = videos
        let index = videos.firstIndex { matchesItem($0.item, item) }
        guard let index else { return nil }
        return Selection(videos: videos, index: index, folderPath: folderPath)
    }

    func selection(at index: Int) -> Selection? {
        let videos = videos
        guard videos.indices.contains(index) else { return nil }
        return Selection(videos: videos, index: index, folderPath: folderPath)
    }

    func isMarked(_ item: DirectoryItem) -> Bool {
        guard item.isVideo, let video = lastPlayed?.video else { return false }
        return matchesItem(item, video.item)
    }

    private func matchesItem(_ lhs: DirectoryItem, _ rhs: DirectoryItem) -> Bool {
        connection != nil ? lhs.path == rhs.path : lhs.id == rhs.id
    }

    func markPlayed(_ selection: Selection) {
        lastPlayed = selection
    }

    func thumbnail(for item: DirectoryItem) -> UIImage? {
        if let connection {
            return pageThumbnails[item.id] ?? thumbnailProvider?.thumbnail(for: .remote(connection.id), item: item)
        }
        return history.first { $0.item.id == item.id }?.thumbnail?()
    }

    func show(returningTo selection: Selection? = nil, inheritingCenter: Bool = false) {
        isVisible = false
        if let selection {
            if let path = selection.folderPath, path != folderPath {
                openFolder(path)
            }
            if let index = items.firstIndex(where: { matchesItem($0, selection.video.item) }) {
                page = index / Self.pageSize
            }
        } else if let folderPath, browser == nil, !isLoading, !loadFailed, folderPath != initialFolder?.path {
            openFolder(folderPath)
        }
        isVisible = true
        gesture.showList(inheritingCenter: inheritingCenter)
        updateActions()
        loadPageThumbnails()
    }

    func resumeAfterBackground() {
        waitsForMenuAfterBackground = true
        retryFailedFolder()
        show()
    }

    func suspend() {
        isVisible = false
        cancelFolderLoad()
        stopPageThumbnails()
        gesture.close()
    }

    func update(
        attitude: simd_quatd, screenRight: SIMD3<Double>, screenUp: SIMD3<Double>, time: TimeInterval
    ) -> Action? {
        guard isVisible else { return nil }
        let wasShowingMenu = gesture.mode == .listMenu
        let action = gesture.update(attitude: attitude, screenRight: screenRight, screenUp: screenUp, time: time)
        if waitsForMenuAfterBackground, gesture.mode == .listMenu {
            waitsForMenuAfterBackground = false
            updateActions()
        }
        switch action {
        case .item(let index):
            let pageItems = pageItems
            guard pageItems.indices.contains(index) else { return nil }
            let item = pageItems[index]
            if item.isDirectory {
                openFolder(item.path)
            } else if let selection = selection(for: item) {
                suspend()
                return .play(selection)
            }
        case .previousPage: changePage(by: -1)
        case .nextPage: changePage(by: 1)
        case .parentFolder:
            if let parentPath { openFolder(parentPath) }
        case .resumeVideo:
            suspend()
            return .resumeVideo
        case .exitStereo:
            suspend()
            return .exit
        case .closeMenu, nil:
            if wasShowingMenu, gesture.mode == .list { retryFailedFolder() }
        default: break
        }
        return nil
    }

    private func updateActions() {
        let visibleCount = pageItems.count
        let listLocked = isLoading || loadFailed || waitsForMenuAfterBackground
        var disabled: Set<HeadGestureMenu.Action> = []
        for index in 0..<Self.pageSize where listLocked || index >= visibleCount {
            disabled.insert(.item(index))
        }
        if listLocked || page == 0 { disabled.insert(.previousPage) }
        if listLocked || page + 1 >= pageCount { disabled.insert(.nextPage) }

        var menuDisabled: Set<HeadGestureMenu.Action> = []
        if parentPath == nil { menuDisabled.insert(.parentFolder) }
        if lastPlayed == nil { menuDisabled.insert(.resumeVideo) }
        gesture.setListActions(disabled: disabled, menuDisabled: menuDisabled)
    }

    private func changePage(by amount: Int) {
        stopPageThumbnails()
        page += amount
        updateActions()
        loadPageThumbnails()
    }

    private func retryFailedFolder() {
        guard loadFailed, let folderPath else { return }
        openFolder(folderPath, reload: true)
    }

    private func openFolder(_ path: String, reload: Bool = false) {
        cancelFolderLoad()
        stopPageThumbnails()
        folderPath = path
        page = 0
        loadFailed = false
        if !reload, let initialFolder, initialFolder.path == path {
            items = Self.playableItems(initialFolder.items)
        } else if !reload, let browser {
            items = Self.playableItems(browser.items)
        } else {
            items = []
            if let pendingBrowser = makeBrowser?(path) {
                loadFolder(pendingBrowser, path: path)
            } else {
                loadFailed = true
            }
        }
        updateActions()
        loadPageThumbnails()
    }

    private func loadFolder(_ browser: FileBrowserViewModel, path: String) {
        isLoading = true
        pendingBrowser = browser
        folderLoadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await browser.loadDirectory()
            guard !Task.isCancelled, let self else {
                // キャンセル後に既存リポジトリの再接続が完了した場合も、その接続を切る。
                browser.prepareForBackground()
                return
            }
            self.pendingBrowser = nil
            self.folderLoadTask = nil
            self.isLoading = false
            self.loadFailed = browser.errorMessage != nil
            if self.loadFailed {
                browser.prepareForBackground()
            } else {
                self.browsers[path] = browser
                self.items = Self.playableItems(browser.items)
            }
            self.updateActions()
            self.loadPageThumbnails()
        }
    }

    private func cancelFolderLoad() {
        folderLoadTask?.cancel()
        folderLoadTask = nil
        pendingBrowser?.prepareForBackground()
        pendingBrowser = nil
        isLoading = false
    }

    private func stopPageThumbnails() {
        thumbnailTasks.forEach { $0.cancel() }
        thumbnailTasks.removeAll()
        pageThumbnails.removeAll()
        browser?.prepareForBackground()
    }

    private func loadPageThumbnails() {
        guard isVisible else { return }
        browser?.resumeNetworkWork()
        if let connection, let thumbnailProvider {
            let source = ContentSource.remote(connection.id)
            thumbnailTasks = pageItems.filter(\.isVideo).map { item in
                Task { [weak self] in
                    guard !Task.isCancelled,
                          let image = await thumbnailProvider.loadThumbnail(
                            for: source, item: item, connection: connection
                          ), !Task.isCancelled else { return }
                    self?.pageThumbnails[item.id] = image
                }
            }
        } else if connection == nil {
            let visibleHistory = history.dropFirst(page * Self.pageSize).prefix(Self.pageSize)
            thumbnailTasks = visibleHistory.compactMap { video in
                guard let loadThumbnail = video.loadThumbnail else { return nil }
                return Task { await loadThumbnail() }
            }
        }
    }
}
