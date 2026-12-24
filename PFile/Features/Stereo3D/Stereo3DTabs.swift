import Foundation
import SwiftData

@MainActor
struct Stereo3DTabs {
    let mediaListRepository: any MediaListRepository
    let remoteConnectionRepository: any RemoteConnectionRepository
    let watchHistoryRepository: any WatchHistoryRepository
    let thumbnailService: ThumbnailService?

    init(environment: AppEnvironment) {
        self.init(
            mediaListRepository: environment.mediaListRepository,
            remoteConnectionRepository: environment.remoteConnectionRepository,
            watchHistoryRepository: environment.watchHistoryRepository,
            thumbnailService: environment.thumbnailService
        )
    }

    init(
        mediaListRepository: any MediaListRepository, remoteConnectionRepository: any RemoteConnectionRepository,
        watchHistoryRepository: any WatchHistoryRepository, thumbnailService: ThumbnailService?
    ) {
        self.mediaListRepository = mediaListRepository
        self.remoteConnectionRepository = remoteConnectionRepository
        self.watchHistoryRepository = watchHistoryRepository
        self.thumbnailService = thumbnailService
    }

    struct Source {
        let connection: RemoteConnection?
        var content: ContentSource { ContentSource(stereoConnection: connection) }
        var isAvailable: Bool { connection.map { !$0.isDeleted && $0.modelContext != nil } ?? true }
    }

    func fromBrowser(
        connection: RemoteConnection, browser: FileBrowserViewModel
    ) -> Stereo3DList {
        let source = Source(connection: connection)
        return makeList(
            browse: browseTab(connection: connection, path: browser.currentPath, browser: browser),
            history: historyTab(source: source), source: source, initialTab: .browse
        )
    }

    func fromPhotoLibrary(items: [DirectoryItem]) -> Stereo3DList {
        let source = Source(connection: nil)
        return makeList(
            browse: photoBrowseTab(initial: items), history: historyTab(source: source),
            source: source, initialTab: .browse
        )
    }

    func fromSearch(
        connection: RemoteConnection, browser: FileBrowserViewModel, results: [DirectoryItem]
    ) -> Stereo3DList {
        let source = Source(connection: connection)
        let videos = results.map { item in
            Stereo3DList.Video(item: item, connection: connection) {
                await playback(item, source: source)
            }
        }
        let search = Stereo3DList.Tab(id: .list(UUID()), title: "検索結果", content: .videos(initial: videos))
        return makeList(
            browse: browseTab(connection: connection, path: browser.currentPath, browser: browser),
            history: historyTab(source: source), source: source, initialTab: search.id, search: search
        )
    }

    func fromMediaList(
        selected: MediaFile, viewModel: MediaListDetailViewModel, lists: [MediaList], browsePath: String?
    ) -> (Stereo3DList, Stereo3DList.Selection)? {
        let current = viewModel.list
        guard !current.isDeleted, current.modelContext != nil,
              let source = Self.mediaSource(for: selected, viewModel: viewModel) else { return nil }
        let tabs = [
            browseTab(source: source, path: browsePath), historyTab(source: source)
        ] + mediaListTabs(lists, source: source, initial: viewModel)
        let initialTab = MainTab.list(current.id)
        guard tabs.contains(where: { $0.id == initialTab }) else { return nil }
        let list = Stereo3DList(tabs: tabs, initialTab: initialTab, thumbnailService: thumbnailService)
        let location = Stereo3DList.VideoLocation(source: source.content, path: selected.path)
        guard let selection = list.selection(at: location) else { return nil }
        return (list, selection)
    }

    static func mediaSource(for file: MediaFile, viewModel: MediaListDetailViewModel) -> Source? {
        guard !file.isDeleted, file.modelContext != nil, file.itemTypeRaw == "video" else { return nil }
        if file.sourceID == ContentSource.photoLibrary.id { return Source(connection: nil) }
        guard let connection = viewModel.sourceConnection(for: file),
              file.sourceID == ContentSource.remote(connection.id).id
                || (file.sourceID.isEmpty && file.connectionId == connection.id) else { return nil }
        return remoteSource(connection, name: file.name)
    }

    static func historySource(for history: WatchHistory, viewModel: WatchHistoryListViewModel) -> Source? {
        guard !history.isDeleted, history.modelContext != nil else { return nil }
        if history.sourceID == ContentSource.photoLibrary.id { return Source(connection: nil) }
        guard let connection = viewModel.sourceConnection(for: history),
              history.sourceID.isEmpty || ContentSource.from(id: history.sourceID) == .remote(connection.id)
        else { return nil }
        return remoteSource(connection, name: history.fileName)
    }

    private static func remoteSource(_ connection: RemoteConnection, name: String) -> Source? {
        let source = Source(connection: connection)
        guard source.isAvailable, connection.serviceType == .smb, Stereo3DList.supports(name) else { return nil }
        return source
    }

    func fromHistory(
        sourceID: String?, browsePath: String?, selected: WatchHistory, viewModel: WatchHistoryListViewModel
    ) -> (Stereo3DList, Stereo3DList.Selection)? {
        guard let source = Self.historySource(for: selected, viewModel: viewModel),
              sourceID == nil || sourceID == source.content.id else { return nil }
        let scope = sourceID == nil && source.connection != nil ? nil : source
        let initial = viewModel.histories.compactMap { history -> (id: UUID, video: Stereo3DList.Video)? in
            guard let video = historyVideo(history, scopedTo: scope, viewModel: viewModel) else { return nil }
            return (history.id, video)
        }
        guard let item = initial.first(where: { $0.id == selected.id })?.video.item else { return nil }
        let history = historyTab(source: scope, initial: initial.map(\.video))
        let list: Stereo3DList
        if let scope {
            list = makeList(
                browse: browseTab(source: scope, path: browsePath),
                history: history, source: scope, initialTab: .history
            )
        } else {
            list = Stereo3DList(tabs: [history], initialTab: .history, thumbnailService: thumbnailService)
        }
        guard let selection = list.selection(for: item) else { return nil }
        return (list, selection)
    }

    private func makeList(
        browse: Stereo3DList.Tab, history: Stereo3DList.Tab, source: Source, initialTab: MainTab,
        search: Stereo3DList.Tab? = nil
    ) -> Stereo3DList {
        Stereo3DList(
            tabs: [search].compactMap { $0 } + [browse, history], initialTab: initialTab,
            loadAdditionalTabs: {
                let lists = try await mediaListRepository.fetchLists(in: source.content.id)
                try Task.checkCancellation()
                return mediaListTabs(lists, source: source)
            },
            thumbnailService: thumbnailService
        )
    }

    private func browseTab(source: Source, path: String?) -> Stereo3DList.Tab {
        guard let connection = source.connection else { return photoBrowseTab() }
        return browseTab(connection: connection, path: path ?? connection.startPath)
    }

    private func photoBrowseTab(initial: [DirectoryItem] = []) -> Stereo3DList.Tab {
        let source = Source(connection: nil)
        func videos(_ items: [DirectoryItem]) -> [Stereo3DList.Video] {
            items.map { item in
                Stereo3DList.Video(item: item, connection: nil) { await playback(item, source: source) }
            }
        }
        return .init(id: .browse, title: "ブラウズ", content: .videos(initial: videos(initial), load: {
            let browser = PhotoLibraryBrowserViewModel()
            await browser.prepare()
            return videos(browser.videoItems)
        }))
    }

    private func browseTab(
        connection: RemoteConnection, path: String, browser: FileBrowserViewModel? = nil
    ) -> Stereo3DList.Tab {
        let sortKey = browser?.sortKey
        let sortOrder = browser?.sortOrder
        let source = Source(connection: connection)
        let browse = Stereo3DList.Browse(
            connection: connection, initialPath: path, initialItems: browser?.filteredItems,
            makeBrowser: { path in
                guard source.isAvailable else { return nil }
                let manager = SMBClientManager()
                guard let repository = try? SMBFileRepository(connection: connection, clientManager: manager) else {
                    return nil
                }
                let connectionID = connection.id
                let browser = FileBrowserViewModel(
                    connection: connection, fileRepository: repository,
                    reconnectHandler: { manager.disconnect(for: connectionID) }, startPath: path
                )
                if let sortKey { browser.sortKey = sortKey }
                if let sortOrder { browser.sortOrder = sortOrder }
                return browser
            },
            resolveVideo: { item in await playback(item, source: source) }
        )
        return .init(id: .browse, title: "ブラウズ", content: .browse(browse))
    }

    private func historyTab(source: Source?, initial: [Stereo3DList.Video] = []) -> Stereo3DList.Tab {
        .init(id: .history, title: "履歴", content: .videos(initial: initial, load: {
            let viewModel = WatchHistoryListViewModel(
                watchHistoryRepository: watchHistoryRepository,
                remoteConnectionRepository: remoteConnectionRepository
            )
            await viewModel.load(sourceID: source?.content.id)
            try Task.checkCancellation()
            guard viewModel.errorMessage == nil else { throw CocoaError(.fileReadUnknown) }
            return viewModel.histories.compactMap { historyVideo($0, scopedTo: source, viewModel: viewModel) }
        }))
    }

    private func historyVideo(
        _ history: WatchHistory, scopedTo scope: Source?, viewModel: WatchHistoryListViewModel
    ) -> Stereo3DList.Video? {
        guard let source = Self.historySource(for: history, viewModel: viewModel),
              scope.map({ $0.isAvailable && $0.content == source.content }) ?? (source.connection != nil)
        else { return nil }
        let item = history.toDirectoryItem()
        let fallback = Stereo3DList.Playback(
            item: item, connection: source.connection, startPosition: history.lastPositionSeconds, resumesPlayback: true
        )
        return .init(item: item, connection: source.connection, storedThumbnail: history.thumbnailData) {
            guard source.connection != nil else { return await playback(item, source: source) }
            guard !Task.isCancelled, !history.isDeleted, history.modelContext != nil,
                  source.isAvailable else { return fallback }
            let resolved = await resolveUsingSMB { manager in
                await viewModel.resolvePlayableHistory(history, smbClientManager: manager)
            }
            guard !Task.isCancelled, !resolved.isDeleted, resolved.modelContext != nil else { return fallback }
            return .init(
                item: resolved.toDirectoryItem(), connection: source.connection,
                startPosition: resolved.lastPositionSeconds, resumesPlayback: true
            )
        }
    }

    private func mediaListTabs(
        _ lists: [MediaList], source: Source, initial: MediaListDetailViewModel? = nil
    ) -> [Stereo3DList.Tab] {
        lists.compactMap { list in
            guard !list.isDeleted, list.modelContext != nil, list.scopeID == source.content.id else { return nil }
            let videos = initial.flatMap { viewModel in
                viewModel.list.id == list.id ? mediaVideos(viewModel, source: source) : nil
            } ?? []
            return mediaListTab(list, source: source, initial: videos)
        }
    }

    private func mediaListTab(
        _ list: MediaList, source: Source, initial: [Stereo3DList.Video]
    ) -> Stereo3DList.Tab {
        .init(id: .list(list.id), title: list.name, content: .videos(initial: initial, load: {
            guard !list.isDeleted, list.modelContext != nil, source.isAvailable else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let viewModel = MediaListDetailViewModel(
                list: list, repository: mediaListRepository,
                remoteConnectionRepository: remoteConnectionRepository,
                fileRepositoryFactory: { _ in nil }
            )
            await viewModel.load()
            try Task.checkCancellation()
            guard !list.isDeleted, list.modelContext != nil, source.isAvailable else {
                throw CocoaError(.fileReadUnknown)
            }
            if let connection = source.connection {
                guard let loaded = viewModel.connections[connection.id], Source(connection: loaded).isAvailable else {
                    throw CocoaError(.fileReadUnknown)
                }
            }
            return mediaVideos(viewModel, source: source)
        }))
    }

    private func mediaVideos(
        _ viewModel: MediaListDetailViewModel, source: Source
    ) -> [Stereo3DList.Video] {
        let list = viewModel.list
        return viewModel.files.compactMap { file in
            guard Self.mediaSource(for: file, viewModel: viewModel)?.content == source.content else { return nil }
            let item = file.toDirectoryItem()
            return .init(item: item, connection: source.connection) {
                guard source.connection != nil, !Task.isCancelled, !file.isDeleted, file.modelContext != nil,
                      !list.isDeleted, list.modelContext != nil, source.isAvailable,
                      viewModel.files.allSatisfy({ !$0.isDeleted && $0.modelContext != nil }) else {
                    return await playback(item, source: source)
                }
                let resolved = await resolveUsingSMB { manager in
                    await viewModel.resolvePlayableFile(file, smbClientManager: manager)
                }
                guard !Task.isCancelled, !resolved.isDeleted, resolved.modelContext != nil else {
                    return await playback(item, source: source)
                }
                return await playback(resolved.toDirectoryItem(), source: source)
            }
        }
    }

    private func resolveUsingSMB<T>(_ resolve: (SMBClientManager) async -> T) async -> T {
        let manager = SMBClientManager()
        defer { manager.disconnectAll() }
        return await withTaskCancellationHandler {
            await resolve(manager)
        } onCancel: {
            manager.disconnectAll()
        }
    }

    private func playback(
        _ item: DirectoryItem, source: Source
    ) async -> Stereo3DList.Playback {
        let resumes = UserDefaults.standard.object(forKey: "Settings.resumePlayback") as? Bool ?? true
        let position = resumes && !Task.isCancelled ? (try? await watchHistoryRepository.fetchLastPosition(
            sourceID: source.content.id, filePath: item.path, fileId: item.fileId
        )) ?? 0 : 0
        return .init(item: item, connection: source.connection, startPosition: position, resumesPlayback: resumes)
    }
}
