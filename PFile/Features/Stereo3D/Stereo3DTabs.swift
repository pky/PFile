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

    func fromBrowser(
        connection: RemoteConnection, browser: FileBrowserViewModel
    ) -> Stereo3DList {
        makeList(
            browse: browseTab(connection: connection, path: browser.currentPath, browser: browser),
            history: historyTab(connection: connection),
            connection: connection, initialTab: .browse
        )
    }

    func fromSearch(
        connection: RemoteConnection, browser: FileBrowserViewModel, results: [DirectoryItem]
    ) -> Stereo3DList {
        let sourceID = ContentSource.remote(connection.id).id
        let videos = results.map { item in
            Stereo3DList.Video(item: item, connection: connection) {
                await playback(item, connection: connection, sourceID: sourceID)
            }
        }
        let search = Stereo3DList.Tab(id: .list(UUID()), title: "検索結果", content: .videos(initial: videos))
        return makeList(
            browse: browseTab(connection: connection, path: browser.currentPath, browser: browser),
            history: historyTab(connection: connection), connection: connection, initialTab: search.id,
            search: search
        )
    }

    func fromMediaList(
        selected: MediaFile, viewModel: MediaListDetailViewModel, lists: [MediaList], browsePath: String?
    ) -> (Stereo3DList, Stereo3DList.Selection)? {
        let current = viewModel.list
        guard !current.isDeleted, current.modelContext != nil,
              let connection = Self.mediaConnection(for: selected, viewModel: viewModel) else { return nil }
        let sourceID = ContentSource.remote(connection.id).id
        let tabs = [
            browseTab(connection: connection, path: browsePath ?? connection.startPath),
            historyTab(connection: connection)
        ] + mediaListTabs(lists, connection: connection, sourceID: sourceID, initial: viewModel)
        let initialTab = MainTab.list(current.id)
        guard tabs.contains(where: { $0.id == initialTab }) else { return nil }
        let list = Stereo3DList(tabs: tabs, initialTab: initialTab, thumbnailService: thumbnailService)
        let location = Stereo3DList.VideoLocation(connectionID: connection.id, path: selected.path)
        guard let selection = list.selection(at: location) else { return nil }
        return (list, selection)
    }

    static func mediaConnection(
        for file: MediaFile, viewModel: MediaListDetailViewModel
    ) -> RemoteConnection? {
        guard !file.isDeleted, file.modelContext != nil, file.itemTypeRaw == "video",
              Stereo3DList.supports(file.name), let connection = viewModel.sourceConnection(for: file),
              !connection.isDeleted, connection.modelContext != nil, connection.serviceType == .smb,
              file.sourceID == ContentSource.remote(connection.id).id
                || (file.sourceID.isEmpty && file.connectionId == connection.id) else { return nil }
        return connection
    }

    func fromHistory(
        sourceID: String?, browsePath: String?, selected: WatchHistory, viewModel: WatchHistoryListViewModel
    ) -> (Stereo3DList, Stereo3DList.Selection)? {
        guard !selected.isDeleted, selected.modelContext != nil,
              let connection = viewModel.sourceConnection(for: selected),
              isAvailable(connection), connection.serviceType == .smb else { return nil }
        let scope: RemoteConnection?
        if let sourceID {
            guard sourceID == ContentSource.remote(connection.id).id else { return nil }
            scope = connection
        } else {
            scope = nil
        }

        let initial = viewModel.histories.compactMap { history -> (id: UUID, video: Stereo3DList.Video)? in
            guard let video = historyVideo(history, scopedTo: scope, viewModel: viewModel) else { return nil }
            return (history.id, video)
        }
        guard let item = initial.first(where: { $0.id == selected.id })?.video.item else { return nil }
        let history = historyTab(connection: scope, initial: initial.map(\.video))
        let list: Stereo3DList
        if let scope {
            list = makeList(
                browse: browseTab(connection: scope, path: browsePath ?? scope.startPath),
                history: history, connection: scope, initialTab: .history
            )
        } else {
            list = Stereo3DList(tabs: [history], initialTab: .history, thumbnailService: thumbnailService)
        }
        guard let selection = list.selection(for: item) else { return nil }
        return (list, selection)
    }

    private func makeList(
        browse: Stereo3DList.Tab, history: Stereo3DList.Tab, connection: RemoteConnection, initialTab: MainTab,
        search: Stereo3DList.Tab? = nil
    ) -> Stereo3DList {
        let sourceID = ContentSource.remote(connection.id).id
        return Stereo3DList(
            tabs: [search].compactMap { $0 } + [browse, history], initialTab: initialTab,
            loadAdditionalTabs: {
                let lists = try await mediaListRepository.fetchLists(in: sourceID)
                try Task.checkCancellation()
                return mediaListTabs(lists, connection: connection, sourceID: sourceID)
            },
            thumbnailService: thumbnailService
        )
    }

    private func browseTab(
        connection: RemoteConnection, path: String, browser: FileBrowserViewModel? = nil
    ) -> Stereo3DList.Tab {
        let sortKey = browser?.sortKey
        let sortOrder = browser?.sortOrder
        let sourceID = ContentSource.remote(connection.id).id
        let browse = Stereo3DList.Browse(
            connection: connection, initialPath: path, initialItems: browser?.filteredItems,
            makeBrowser: { path in
                guard isAvailable(connection) else { return nil }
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
            resolveVideo: { item in await playback(item, connection: connection, sourceID: sourceID) }
        )
        return .init(id: .browse, title: "ブラウズ", content: .browse(browse))
    }

    private func historyTab(connection: RemoteConnection?, initial: [Stereo3DList.Video] = []) -> Stereo3DList.Tab {
        let sourceID = connection.map { ContentSource.remote($0.id).id }
        return .init(id: .history, title: "履歴", content: .videos(initial: initial, load: {
            let viewModel = WatchHistoryListViewModel(
                watchHistoryRepository: watchHistoryRepository,
                remoteConnectionRepository: remoteConnectionRepository
            )
            await viewModel.load(sourceID: sourceID)
            try Task.checkCancellation()
            guard viewModel.errorMessage == nil else { throw CocoaError(.fileReadUnknown) }
            return viewModel.histories.compactMap { historyVideo($0, scopedTo: connection, viewModel: viewModel) }
        }))
    }

    private func historyVideo(
        _ history: WatchHistory, scopedTo scope: RemoteConnection?, viewModel: WatchHistoryListViewModel
    ) -> Stereo3DList.Video? {
        guard !history.isDeleted, history.modelContext != nil,
              let connection = viewModel.sourceConnection(for: history),
              isAvailable(connection), connection.serviceType == .smb,
              history.sourceID.isEmpty || ContentSource.from(id: history.sourceID) == .remote(connection.id),
              scope == nil || (scope.map(isAvailable) == true && scope?.id == connection.id) else { return nil }
        let item = history.toDirectoryItem()
        guard item.isVideo, Stereo3DList.supports(item.name) else { return nil }
        let fallback = Stereo3DList.Playback(
            item: item, connection: connection, startPosition: history.lastPositionSeconds, resumesPlayback: true
        )
        return .init(item: item, connection: connection, storedThumbnail: history.thumbnailData) {
            guard !Task.isCancelled, !history.isDeleted, history.modelContext != nil,
                  isAvailable(connection) else { return fallback }
            let resolved = await resolveUsingSMB { manager in
                await viewModel.resolvePlayableHistory(history, smbClientManager: manager)
            }
            guard !Task.isCancelled, !resolved.isDeleted, resolved.modelContext != nil else { return fallback }
            return .init(
                item: resolved.toDirectoryItem(), connection: connection,
                startPosition: resolved.lastPositionSeconds, resumesPlayback: true
            )
        }
    }

    private func mediaListTabs(
        _ lists: [MediaList], connection: RemoteConnection, sourceID: String,
        initial: MediaListDetailViewModel? = nil
    ) -> [Stereo3DList.Tab] {
        lists.compactMap { list in
            guard !list.isDeleted, list.modelContext != nil, list.scopeID == sourceID else { return nil }
            let videos = initial.flatMap { viewModel in
                viewModel.list.id == list.id ? mediaVideos(viewModel, connection: connection, sourceID: sourceID) : nil
            } ?? []
            return mediaListTab(list, connection: connection, sourceID: sourceID, initial: videos)
        }
    }

    private func mediaListTab(
        _ list: MediaList, connection: RemoteConnection, sourceID: String, initial: [Stereo3DList.Video]
    ) -> Stereo3DList.Tab {
        .init(id: .list(list.id), title: list.name, content: .videos(initial: initial, load: {
            guard !list.isDeleted, list.modelContext != nil, isAvailable(connection) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let viewModel = MediaListDetailViewModel(
                list: list, repository: mediaListRepository,
                remoteConnectionRepository: remoteConnectionRepository,
                fileRepositoryFactory: { _ in nil }
            )
            await viewModel.load()
            try Task.checkCancellation()
            guard !list.isDeleted, list.modelContext != nil, isAvailable(connection),
                  let loadedConnection = viewModel.connections[connection.id], isAvailable(loadedConnection) else {
                throw CocoaError(.fileReadUnknown)
            }
            return mediaVideos(viewModel, connection: connection, sourceID: sourceID)
        }))
    }

    private func mediaVideos(
        _ viewModel: MediaListDetailViewModel, connection: RemoteConnection, sourceID: String
    ) -> [Stereo3DList.Video] {
        let list = viewModel.list
        return viewModel.files.compactMap { file in
            guard let source = Self.mediaConnection(for: file, viewModel: viewModel),
                  source.id == connection.id else { return nil }
            let item = file.toDirectoryItem()
            return .init(item: item, connection: connection) {
                guard !Task.isCancelled, !file.isDeleted, file.modelContext != nil,
                      !list.isDeleted, list.modelContext != nil, isAvailable(connection),
                      viewModel.files.allSatisfy({ !$0.isDeleted && $0.modelContext != nil }) else {
                    return await playback(item, connection: connection, sourceID: sourceID)
                }
                let resolved = await resolveUsingSMB { manager in
                    await viewModel.resolvePlayableFile(file, smbClientManager: manager)
                }
                guard !Task.isCancelled, !resolved.isDeleted, resolved.modelContext != nil else {
                    return await playback(item, connection: connection, sourceID: sourceID)
                }
                return await playback(resolved.toDirectoryItem(), connection: connection, sourceID: resolved.sourceID)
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
        _ item: DirectoryItem, connection: RemoteConnection, sourceID: String
    ) async -> Stereo3DList.Playback {
        let resumes = UserDefaults.standard.object(forKey: "Settings.resumePlayback") as? Bool ?? true
        let position = resumes && !Task.isCancelled ? (try? await watchHistoryRepository.fetchLastPosition(
            sourceID: sourceID, filePath: item.path, fileId: item.fileId
        )) ?? 0 : 0
        return .init(item: item, connection: connection, startPosition: position, resumesPlayback: resumes)
    }

    private func isAvailable(_ connection: RemoteConnection) -> Bool {
        !connection.isDeleted && connection.modelContext != nil
    }
}
