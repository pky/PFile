import Foundation
import SwiftData

@MainActor
struct Stereo3DTabs {
    let environment: AppEnvironment

    func fromBrowser(
        connection: RemoteConnection, browser: FileBrowserViewModel
    ) -> Stereo3DList {
        makeList(
            browse: browseTab(connection: connection, path: browser.currentPath, browser: browser),
            history: historyTab(connection: connection),
            connection: connection, initialTab: .browse
        )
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
            list = Stereo3DList(tabs: [history], initialTab: .history, thumbnailService: environment.thumbnailService)
        }
        guard let selection = list.selection(for: item) else { return nil }
        return (list, selection)
    }

    private func makeList(
        browse: Stereo3DList.Tab, history: Stereo3DList.Tab, connection: RemoteConnection, initialTab: MainTab
    ) -> Stereo3DList {
        let sourceID = ContentSource.remote(connection.id).id
        return Stereo3DList(
            tabs: [browse, history], initialTab: initialTab,
            loadAdditionalTabs: {
                let lists = try await environment.mediaListRepository.fetchLists(in: sourceID)
                    .filter { !$0.isDeleted && $0.modelContext != nil }
                try Task.checkCancellation()
                let listsByID = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
                return TabNavigator.allTabs(lists: lists).compactMap { tab in
                    guard case .list(let id) = tab, let list = listsByID[id] else { return nil }
                    return mediaListTab(list, connection: connection, sourceID: sourceID)
                }
            },
            thumbnailService: environment.thumbnailService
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
                watchHistoryRepository: environment.watchHistoryRepository,
                remoteConnectionRepository: environment.remoteConnectionRepository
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

    private func mediaListTab(
        _ list: MediaList, connection: RemoteConnection, sourceID: String
    ) -> Stereo3DList.Tab {
        .init(id: .list(list.id), title: list.name, content: .videos(load: {
            guard !list.isDeleted, list.modelContext != nil, isAvailable(connection) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let viewModel = MediaListDetailViewModel(
                list: list, repository: environment.mediaListRepository,
                remoteConnectionRepository: environment.remoteConnectionRepository,
                fileRepositoryFactory: { _ in nil }
            )
            await viewModel.load()
            try Task.checkCancellation()
            guard !list.isDeleted, list.modelContext != nil, isAvailable(connection),
                  let loadedConnection = viewModel.connections[connection.id], isAvailable(loadedConnection) else {
                throw CocoaError(.fileReadUnknown)
            }
            return viewModel.files.compactMap { file -> Stereo3DList.Video? in
                guard !file.isDeleted, file.modelContext != nil,
                      file.itemTypeRaw == "video",
                      file.sourceID == sourceID || (file.sourceID.isEmpty && file.connectionId == connection.id),
                      viewModel.sourceConnection(for: file)?.id == connection.id,
                      Stereo3DList.supports(file.name) else { return nil }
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
        }))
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
        let position = resumes && !Task.isCancelled ? (try? await environment.watchHistoryRepository.fetchLastPosition(
            sourceID: sourceID, filePath: item.path, fileId: item.fileId
        )) ?? 0 : 0
        return .init(item: item, connection: connection, startPosition: position, resumesPlayback: resumes)
    }

    private func isAvailable(_ connection: RemoteConnection) -> Bool {
        !connection.isDeleted && connection.modelContext != nil
    }
}
