import Foundation
import Observation
import simd
import UIKit

@MainActor
@Observable
final class Stereo3DList {
    struct Playback {
        let item: DirectoryItem
        let connection: RemoteConnection?
        let startPosition: Double
        let resumesPlayback: Bool

        var source: ContentSource { ContentSource(stereoConnection: connection) }
        var location: VideoLocation { VideoLocation(source: source, path: item.path) }
    }

    struct VideoLocation: Hashable {
        let source: ContentSource
        let path: String
    }

    struct Video {
        let item: DirectoryItem
        let connection: RemoteConnection?
        var storedThumbnail: Data? = nil
        let resolve: @MainActor () async -> Playback

        var source: ContentSource { ContentSource(stereoConnection: connection) }
        var location: VideoLocation { VideoLocation(source: source, path: item.path) }
    }

    struct Selection {
        let videos: [Video]
        let index: Int
        let tab: MainTab
        let folderPath: String?

        var video: Video { videos[index] }

        func offset(by amount: Int) -> Selection? {
            let next = index + amount
            guard videos.indices.contains(next) else { return nil }
            return Selection(videos: videos, index: next, tab: tab, folderPath: folderPath)
        }
    }

    struct Browse {
        let connection: RemoteConnection
        let initialPath: String
        var initialItems: [DirectoryItem]? = nil
        let makeBrowser: (String) -> FileBrowserViewModel?
        let resolveVideo: @MainActor (DirectoryItem) async -> Playback
    }

    struct Tab {
        enum Content {
            case browse(Browse)
            case videos(initial: [Video] = [], load: (@MainActor () async throws -> [Video])? = nil)
        }

        let id: MainTab
        let title: String
        let content: Content
    }

    enum Action {
        case play(Selection)
        case resumeVideo
        case exit
    }

    let gesture = HeadGestureMenu()
    private static let pageSize = 6

    private var tabs: [Tab]
    private var tabIndex: Int
    private let loadAdditionalTabs: (@MainActor () async throws -> [Tab])?
    private let thumbnailService: ThumbnailService?
    private let browse: Browse?
    private let rootPath: String?
    private var savedFolder: String?
    private var savedPages: [MainTab: Int] = [:]
    private var videosInTab: [Video] = []
    private var items: [DirectoryItem] = []
    private var returningTo: VideoLocation?
    private var lastPlayed: (selection: Selection, location: VideoLocation)?
    private var mark: (tab: MainTab, locations: Set<VideoLocation>)?

    private(set) var page = 0
    private(set) var isLoading = false
    private(set) var loadFailed = false
    private(set) var tabLoadFailed = false
    private(set) var waitsForMenuAfterBackground = false
    private(set) var folderPath: String?
    private var pageThumbnails: [UUID: UIImage] = [:]

    @ObservationIgnored private var browsers: [String: FileBrowserViewModel] = [:]
    @ObservationIgnored private var pendingBrowser: FileBrowserViewModel?
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var additionalTabsTask: Task<Void, Never>?
    @ObservationIgnored private var didLoadAdditionalTabs = false
    @ObservationIgnored private var thumbnailTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var thumbnailManager: SMBClientManager?
    @ObservationIgnored private var isVisible = false

    init(
        tabs: [Tab], initialTab: MainTab,
        loadAdditionalTabs: (@MainActor () async throws -> [Tab])? = nil,
        thumbnailService: ThumbnailService? = nil
    ) {
        precondition(!tabs.isEmpty)
        self.tabs = tabs
        tabIndex = tabs.firstIndex { $0.id == initialTab } ?? 0
        self.loadAdditionalTabs = loadAdditionalTabs
        self.thumbnailService = thumbnailService
        let browse = tabs.lazy.compactMap { tab -> Browse? in
            if case .browse(let browse) = tab.content { return browse }
            return nil
        }.first
        self.browse = browse
        rootPath = browse?.connection.startPath
        savedFolder = browse?.initialPath
        if tabs[tabIndex].id == .browse, let browse {
            folderPath = browse.initialPath
            setBrowseItems(browse.initialItems ?? [])
        } else if case .videos(let initial, _) = tabs[tabIndex].content {
            setVideos(initial)
        }
    }

    static func supports(_ name: String) -> Bool {
        ["mp4", "m4v", "mov"].contains((name as NSString).pathExtension.lowercased())
    }

    var tabID: MainTab { tabs[tabIndex].id }
    var showsTabs: Bool { tabs.count > 1 }

    func tabTitle(offset: Int = 0) -> String? {
        let index = tabIndex + offset
        return tabs.indices.contains(index) ? tabs[index].title : nil
    }

    var contentName: String {
        guard let folderPath else { return tabTitle() ?? "" }
        if folderPath == "/" { return browse?.connection.displayName ?? "/" }
        return (folderPath as NSString).lastPathComponent
    }

    var contentKind: String {
        switch tabID {
        case .browse: browse == nil ? ContentSource.photoLibrary.displayName : "フォルダ"
        case .history: "履歴"
        case .list: "リスト"
        }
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

    func selection(for item: DirectoryItem) -> Selection? {
        guard let index = videosInTab.firstIndex(where: { $0.item.id == item.id }) else { return nil }
        return Selection(videos: videosInTab, index: index, tab: tabID, folderPath: folderPath)
    }

    func selection(at location: VideoLocation) -> Selection? {
        guard let video = videosInTab.first(where: { $0.location == location }) else { return nil }
        return selection(for: video.item)
    }

    func isMarked(_ item: DirectoryItem) -> Bool {
        guard let mark, mark.tab == tabID,
              let video = video(for: item) else { return false }
        return mark.locations.contains(video.location)
    }

    func markPlayed(_ selection: Selection, location: VideoLocation) {
        lastPlayed = (selection, location)
    }

    func thumbnail(for item: DirectoryItem) -> UIImage? {
        pageThumbnails[item.id]
    }

    func show(returningTo selection: Selection? = nil, inheritingCenter: Bool = false) {
        var keepsPage = false
        if let selection, let index = tabs.firstIndex(where: { $0.id == selection.tab }) {
            keepsPage = tabIndex == index && folderPath == selection.folderPath
                && videosInTab.contains { $0.location == selection.video.location }
            tabIndex = index
            if selection.tab == .browse { savedFolder = selection.folderPath }
            let original = selection.video.location
            let resolved = lastPlayed.flatMap { played in
                played.selection.tab == selection.tab && played.selection.video.location == original
                    ? played.location : nil
            } ?? original
            mark = (selection.tab, [original, resolved])
            returningTo = resolved
        }
        isVisible = true
        gesture.showList(inheritingCenter: inheritingCenter)
        if keepsPage {
            restorePage()
            updateActions()
            loadPageThumbnails()
        } else {
            loadCurrentTab(reloadFolder: loadFailed)
        }
        fetchAdditionalTabs()
    }

    func resumeAfterBackground() {
        waitsForMenuAfterBackground = true
        show()
    }

    func suspend() {
        isVisible = false
        cancelLoad()
        additionalTabsTask?.cancel()
        additionalTabsTask = nil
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
        case .previousTab: changeTab(by: -1)
        case .nextTab: changeTab(by: 1)
        case .parentFolder:
            if let parentPath { openFolder(parentPath) }
        case .resumeVideo:
            suspend()
            return .resumeVideo
        case .exitStereo:
            suspend()
            return .exit
        case .closeMenu, nil:
            if wasShowingMenu, gesture.mode == .list {
                if loadFailed { loadCurrentTab(reloadFolder: true) }
                fetchAdditionalTabs()
            }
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
        if waitsForMenuAfterBackground { disabled.insert(.exitStereo) }
        if waitsForMenuAfterBackground || tabIndex == 0 { disabled.insert(.previousTab) }
        if waitsForMenuAfterBackground || tabIndex == tabs.count - 1 { disabled.insert(.nextTab) }

        var menuDisabled: Set<HeadGestureMenu.Action> = []
        if parentPath == nil { menuDisabled.insert(.parentFolder) }
        if lastPlayed == nil { menuDisabled.insert(.resumeVideo) }
        gesture.setListActions(disabled: disabled, menuDisabled: menuDisabled, showsTabs: showsTabs)
    }

    private func changePage(by amount: Int) {
        stopPageThumbnails()
        page += amount
        savedPages[tabID] = page
        updateActions()
        loadPageThumbnails()
    }

    private func changeTab(by amount: Int) {
        returningTo = nil
        tabIndex += amount
        gesture.didChangeTab()
        loadCurrentTab()
    }

    private func openFolder(_ path: String) {
        savedFolder = path
        savedPages[.browse] = 0
        loadCurrentTab()
    }

    private func loadCurrentTab(reloadFolder: Bool = false) {
        cancelLoad()
        stopPageThumbnails()
        page = savedPages[tabID] ?? 0
        loadFailed = false
        switch tabs[tabIndex].content {
        case .browse(let browse):
            let path = savedFolder ?? browse.initialPath
            folderPath = path
            if !reloadFolder, let browser {
                setBrowseItems(browser.items)
            } else if !reloadFolder, path == browse.initialPath, let initial = browse.initialItems {
                setBrowseItems(initial)
            } else if let browser = browse.makeBrowser(path) {
                setBrowseItems([])
                pendingBrowser = browser
                startLoad { [weak self] in
                    await browser.loadDirectory()
                    guard !Task.isCancelled, let self else {
                        // 再接続がキャンセルより後に終わった場合も接続を閉じる。
                        browser.prepareForBackground()
                        return
                    }
                    self.pendingBrowser = nil
                    if browser.errorMessage != nil {
                        browser.prepareForBackground()
                        self.loadFailed = true
                    } else {
                        self.browsers[path] = browser
                        self.setBrowseItems(browser.items)
                    }
                }
            } else {
                setBrowseItems([])
                loadFailed = true
            }
        case .videos(let initial, let load):
            folderPath = nil
            if let load {
                setVideos([])
                startLoad { [weak self] in
                    do {
                        let videos = try await load()
                        guard !Task.isCancelled else { return }
                        self?.setVideos(videos)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.loadFailed = true
                    }
                }
            } else {
                setVideos(initial)
            }
        }
        if !isLoading, !loadFailed { restorePage() }
        updateActions()
        loadPageThumbnails()
    }

    private func startLoad(_ operation: @escaping @MainActor () async -> Void) {
        isLoading = true
        loadTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await operation()
            guard !Task.isCancelled, let self else { return }
            self.loadTask = nil
            self.isLoading = false
            if !self.loadFailed { self.restorePage() }
            self.updateActions()
            self.loadPageThumbnails()
        }
    }

    private func cancelLoad() {
        loadTask?.cancel()
        loadTask = nil
        pendingBrowser?.prepareForBackground()
        pendingBrowser = nil
        isLoading = false
    }

    private func fetchAdditionalTabs() {
        guard !didLoadAdditionalTabs, additionalTabsTask == nil, let loadAdditionalTabs else { return }
        additionalTabsTask = Task { [weak self] in
            let tabs = try? await loadAdditionalTabs()
            guard !Task.isCancelled, let self else { return }
            self.additionalTabsTask = nil
            self.tabLoadFailed = tabs == nil
            if let tabs {
                self.tabs.append(contentsOf: tabs)
                self.didLoadAdditionalTabs = true
                self.updateActions()
            }
        }
    }

    private func setBrowseItems(_ entries: [DirectoryItem]) {
        guard let browse else { return }
        items = entries.filter { $0.isDirectory || ($0.isVideo && Self.supports($0.name)) }
        videosInTab = items.filter(\.isVideo).map { item in
            Video(item: item, connection: browse.connection) { await browse.resolveVideo(item) }
        }
    }

    private func setVideos(_ videos: [Video]) {
        videosInTab = videos.filter { $0.item.isVideo && ($0.source == .photoLibrary || Self.supports($0.item.name)) }
        items = videosInTab.map(\.item)
    }

    private func restorePage() {
        if let returningTo,
           let video = videosInTab.first(where: { $0.location == returningTo })
               ?? videosInTab.first(where: { mark?.locations.contains($0.location) == true }),
           let index = items.firstIndex(where: { $0.id == video.item.id }) {
            page = index / Self.pageSize
        }
        returningTo = nil
        page = min(page, pageCount - 1)
        savedPages[tabID] = page
    }

    private func video(for item: DirectoryItem) -> Video? {
        videosInTab.first { $0.item.id == item.id }
    }

    private func stopPageThumbnails() {
        thumbnailTasks.forEach { $0.cancel() }
        thumbnailTasks.removeAll()
        thumbnailManager?.disconnectAll()
        thumbnailManager = nil
        pageThumbnails.removeAll()
        browser?.prepareForBackground()
    }

    private func loadPageThumbnails() {
        guard isVisible, !isLoading, !loadFailed else { return }
        let manager = SMBClientManager()
        let provider = thumbnailService.map { MediaThumbnailProvider(thumbnailService: $0, smbClientManager: manager) }
        thumbnailManager = manager
        thumbnailTasks = pageItems.compactMap { item in
            guard let video = video(for: item) else { return nil }
            let source = video.source
            return Task { [weak self] in
                guard !Task.isCancelled else { return }
                let image = provider?.thumbnail(for: source, item: item)
                    ?? video.storedThumbnail.flatMap(UIImage.init(data:)).flatMap(ThumbnailImageNormalizer.normalize)
                if let image {
                    self?.pageThumbnails[item.id] = image
                    return
                }
                let loaded = await provider?.loadThumbnail(for: source, item: item, connection: video.connection)
                guard !Task.isCancelled else {
                    manager.disconnectAll()
                    return
                }
                if let loaded { self?.pageThumbnails[item.id] = loaded }
            }
        }
    }
}

extension ContentSource {
    init(stereoConnection: RemoteConnection?) {
        self = stereoConnection.map { .remote($0.id) } ?? .photoLibrary
    }
}
