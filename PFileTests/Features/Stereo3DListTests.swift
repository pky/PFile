@testable import PFile
import Foundation
import simd
import SwiftData
import Testing

@MainActor
struct Stereo3DListTests {
    @Test("検索結果とリストから開いた3D再生は、元の並びで前後の動画を選び、対応するタブから始まる")
    func searchAndMediaListPlayback() async throws {
        let container = try ModelContainer(
            for: RemoteConnection.self, MediaList.self, MediaFile.self, WatchHistory.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        context.insert(connection)
        let sourceID = ContentSource.remote(connection.id).id
        let lists = ["前", "選択中", "次"].enumerated().map { index, name in
            let list = MediaList(name: name, scopeID: sourceID, sortOrder: index)
            context.insert(list)
            return list
        }
        let items = ["C.mov", "A.avi", "B.mp4", "A.m4v"].map { movie($0, in: "/映画/短編") }
        for (index, item) in items.enumerated() {
            let file = MediaFile(
                connectionId: connection.id, path: item.path, name: item.name, itemTypeRaw: "video",
                addedAt: Date(timeIntervalSince1970: Double(index))
            )
            context.insert(file)
            lists[1].items.append(file)
        }
        try context.save()
        let repository = MediaListRepositoryImpl(context: context)
        let connections = RemoteConnectionRepositoryImpl(context: context)
        let tabs = Stereo3DTabs(
            mediaListRepository: repository, remoteConnectionRepository: connections,
            watchHistoryRepository: WatchHistoryRepositoryImpl(context: context), thumbnailService: nil
        )
        let detail = MediaListDetailViewModel(
            list: lists[1], repository: repository, remoteConnectionRepository: connections
        )
        await detail.load()
        detail.sortKey = .listAddedAt
        detail.sortOrder = .descending
        let selected = try #require(detail.files.first { $0.name == "B.mp4" })
        let (list, selection) = try #require(tabs.fromMediaList(
            selected: selected, viewModel: detail, lists: lists, browsePath: "/映画/短編"
        ))
        #expect(list.tabID == .list(lists[1].id))
        #expect((-3...1).compactMap { list.tabTitle(offset: $0) } == ["ブラウズ", "履歴", "前", "選択中", "次"])
        #expect(selection.offset(by: -1)?.video.item.name == "A.m4v")
        #expect(selection.offset(by: 1)?.video.item.name == "C.mov")

        let browser = FileBrowserViewModel(
            connection: connection, fileRepository: MockFileRepository(), startPath: "/映画/短編"
        )
        let search = tabs.fromSearch(connection: connection, browser: browser, results: items)
        let result = try #require(search.selection(for: items[2]))
        #expect(search.tabTitle() == "検索結果")
        #expect(search.tabTitle(offset: -1) == nil)
        #expect(result.offset(by: -1)?.video.item.name == "C.mov")
        #expect(result.offset(by: 1)?.video.item.name == "A.m4v")
        search.show(returningTo: result)
        await search.additionalTabsTask?.value
        #expect((0...5).compactMap { search.tabTitle(offset: $0) } == ["検索結果", "ブラウズ", "履歴", "前", "選択中", "次"])
        #expect(search.loadTask == nil)
        search.suspend()
    }

    @Test("フォトライブラリの履歴とリストでは写真とNASを除き、元の順番と視聴位置で再生する")
    func photoLibraryHistoryAndMediaListPlayback() async throws {
        let container = try ModelContainer(
            for: RemoteConnection.self, MediaList.self, MediaFile.self, WatchHistory.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        context.insert(connection)
        let source = ContentSource.photoLibrary
        let list = MediaList(name: "動画", scopeID: source.id, sortOrder: 0)
        context.insert(list)
        let paths = ["phasset://C", "phasset://B", "phasset://A"]
        for (index, path) in paths.enumerated() {
            let date = Date(timeIntervalSince1970: Double(index * 2))
            let file = MediaFile(
                connectionId: source.storageUUID, sourceID: source.id, path: path,
                name: "撮影日時\(index)", itemTypeRaw: "video", addedAt: date
            )
            context.insert(file)
            list.items.append(file)
            let history = WatchHistory(
                sourceID: source.id, filePath: path, fileName: file.name, lastPositionSeconds: 42
            )
            history.watchedAt = date
            context.insert(history)
        }
        let photo = MediaFile(
            connectionId: source.storageUUID, sourceID: source.id, path: "phasset://写真",
            name: "撮影日時", itemTypeRaw: "image", addedAt: Date(timeIntervalSince1970: 1)
        )
        let remote = MediaFile(
            connectionId: connection.id, path: paths[1], name: "映画.mp4", itemTypeRaw: "video",
            addedAt: Date(timeIntervalSince1970: 3)
        )
        context.insert(photo)
        context.insert(remote)
        list.items.append(contentsOf: [photo, remote])
        context.insert(WatchHistory(
            connection: connection, filePath: paths[1], fileName: remote.name, lastPositionSeconds: 99
        ))
        try context.save()
        let repository = MediaListRepositoryImpl(context: context)
        let connections = RemoteConnectionRepositoryImpl(context: context)
        let histories = WatchHistoryRepositoryImpl(context: context)
        let tabs = Stereo3DTabs(
            mediaListRepository: repository, remoteConnectionRepository: connections,
            watchHistoryRepository: histories, thumbnailService: nil
        )
        let detail = MediaListDetailViewModel(
            list: list, repository: repository, remoteConnectionRepository: connections
        )
        await detail.load()
        detail.sortKey = .listAddedAt
        detail.sortOrder = .ascending
        let selected = try #require(detail.files.first { $0.sourceID == source.id && $0.path == paths[1] })
        let (_, fromList) = try #require(tabs.fromMediaList(
            selected: selected, viewModel: detail, lists: [list], browsePath: nil
        ))
        let history = WatchHistoryListViewModel(
            watchHistoryRepository: histories, remoteConnectionRepository: connections
        )
        await history.load()
        let entry = try #require(history.histories.first { $0.sourceID == source.id && $0.filePath == paths[1] })
        let (_, fromHistory) = try #require(tabs.fromHistory(
            sourceID: source.id, browsePath: nil, selected: entry, viewModel: history
        ))
        let resumes = UserDefaults.standard.object(forKey: "Settings.resumePlayback") as? Bool ?? true
        for selection in [fromList, fromHistory] {
            let expected = selection.tab == .history ? Array(paths.reversed()) : paths
            #expect(selection.videos.map { $0.item.path } == expected)
            #expect(selection.offset(by: -1)?.video.item.path == expected[0])
            #expect(selection.offset(by: 1)?.video.item.path == expected[2])
            let playback = await selection.video.resolve()
            #expect(playback.connection == nil)
            #expect(playback.startPosition == (resumes ? 42 : 0))
        }
    }

    enum FolderRetry: CaseIterable {
        case closeMenu, menuTimeout, background
    }

    @Test("一覧の2番目と5番目を見比べてもメニューが開かず、中央から右上の動画を選べる", arguments: [false, true])
    func comparingTwoListItemsKeepsTheListCenter(startsBelow: Bool) {
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        let entries = (1...6).map { index in
            let item = movie("\(index).mp4", in: connection.startPath)
            return Stereo3DList.Video(item: item, connection: connection) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
        let list = historyList(entries)
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        if !startsBelow { input.move(to: [0, 5.76], ticks: 36) }
        for _ in 0..<2 {
            input.move(to: [0, -5.76], ticks: 36)
            input.move(to: [0, 5.76], ticks: 36)
        }
        #expect(list.gesture.mode == .list)
        input.hold(0, 0, seconds: 5.1)
        #expect(list.gesture.presentation?.cursor == .zero)
        #expect(input.selections.isEmpty)
        input.hold(7.8, 5.76, seconds: 2.1)
        #expect(input.selections.map(\.video.item.path) == [entries[2].item.path])
    }

    @Test("左右の列へまたがって見比べても、正面が少し上にずれていても、メニューが開かない", arguments: [
        [SIMD2(0, -5.76), SIMD2(7.8, 0), SIMD2(7.8, -5.76), SIMD2(7.8, 5.76)],
        [SIMD2(0, -5.76), SIMD2(-7.8, 0), SIMD2(-7.8, -5.76), SIMD2(-7.8, 5.76)],
        [SIMD2(0, 1.5), SIMD2(0, -5.76), SIMD2(0, 5.76), SIMD2(0, -5.76), SIMD2(0, 5.76)]
    ])
    func comparingAcrossColumnsKeepsTheList(path: [SIMD2<Double>]) {
        let list = historyList(historyVideos(count: 18))
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.hold(7.8, 0, seconds: 1.6)
        #expect(list.page == 1)
        input.move(to: .zero)
        for target in path {
            input.move(to: target)
            input.hold(target.x, target.y, seconds: 0.25)
            #expect(list.gesture.mode == .list)
        }
    }

    @Test(
        "一覧中央から深さ6度、10度、20度の2回のうなずきで、戻しが浅くてもメニューを開く",
        arguments: [6.0, 10.0, 20.0], [0.6, 1.0]
    )
    func doubleNodFromListCenter(depth: Double, returnFraction: Double) {
        let list = historyList(historyVideos(count: 6))
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.move(to: [0, -depth])
        input.move(to: [0, -depth * (1 - returnFraction)])
        #expect(list.gesture.mode == .list)
        input.move(to: [0, -depth * (2 - returnFraction)])
        input.move(to: .zero)
        #expect(list.gesture.mode == .listMenu)
    }

    @Test("ゴーグルをつけ直してから2回うなずくまで動画もページ送りも決定しない")
    func returningFromBackgroundWaitsForDoubleNod() {
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        let entries = (1...8).map { index in
            let item = movie("\(index).mp4", in: connection.startPath)
            return Stereo3DList.Video(item: item, connection: connection) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
        let list = historyList(entries)
        let input = HeadInput(list: list)
        list.show()
        list.suspend()
        list.resumeAfterBackground()
        #expect(list.waitsForMenuAfterBackground)
        input.hold(0, 0, seconds: 1)
        input.hold(7.8, 0, seconds: 1.7)
        input.hold(-7.8, 5.76, seconds: 2.1)
        #expect(list.page == 0)
        #expect(input.selections.isEmpty)

        input.openMenu()
        #expect(!list.waitsForMenuAfterBackground)
        input.hold(0, 0, seconds: 5)
        #expect(list.gesture.mode == .list)
        input.hold(7.8, 0, seconds: 1.6)
        #expect(list.page == 1)
        input.hold(-7.8, 5.76, seconds: 2.1)
        #expect(input.selections.map(\.video.item.path) == [entries[6].item.path])
    }

    @Test("読み込めなかった開始フォルダをメニューを閉じるか復帰して読み直す", arguments: FolderRetry.allCases)
    func failedFolderRetries(trigger: FolderRetry) async throws {
        let root = "/映画"
        let child = directory("短編", in: root)
        let firstMovie = movie("短編.mp4", in: child.path)
        let rootMovie = movie("映画.mp4", in: root)
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: root)
        let repository = DelayedFolderRepository(folders: [root: [rootMovie]], firstFailurePath: root)
        var rootRequests = 0
        let list = browseList(
            connection: connection, path: child.path, items: [firstMovie],
            makeBrowser: { path in
                if path == root { rootRequests += 1 }
                return FileBrowserViewModel(connection: connection, fileRepository: repository, startPath: path)
            },
            resolveVideo: { .init(item: $0, connection: connection, startPosition: 0, resumesPlayback: true) }
        )
        let input = HeadInput(list: list)
        list.show()
        input.openMenu()
        input.hold(0, 5.76, seconds: 1.6)
        let firstLoad = try #require(list.loadTask)
        await firstLoad.value
        #expect(list.folderPath == root)
        #expect(list.loadFailed)
        #expect(rootRequests == 1)

        switch trigger {
        case .background:
            list.suspend()
            list.resumeAfterBackground()
        case .closeMenu:
            input.openMenu()
            input.hold(0, 0, seconds: 5)
        case .menuTimeout:
            input.openMenu()
            input.hold(60, 0, seconds: 5.1)
        }
        let retry = try #require(list.loadTask)
        await retry.value
        #expect(rootRequests == 2)
        #expect(!list.loadFailed)
        #expect(list.folderPath == root)
        #expect(list.pageItems.map(\.path) == [rootMovie.path])
    }

    @Test("フォルダの読み込みを待ったあと別の枠へ直接向くと動画を選べる")
    func movingDirectlyToAnotherSlotAfterLoading() async throws {
        let root = "/映画"
        let child = directory("短編", in: root)
        let movies = [movie("1.mp4", in: child.path), movie("2.mp4", in: child.path)]
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: root)
        let repository = DelayedFolderRepository(folders: [:], delayedPath: child.path)
        let list = browseList(
            connection: connection, path: root, items: [child],
            makeBrowser: { FileBrowserViewModel(connection: connection, fileRepository: repository, startPath: $0) },
            resolveVideo: { .init(item: $0, connection: connection, startPosition: 0, resumesPlayback: true) }
        )
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.hold(-7.8, 5.76, seconds: 2.1)
        let load = try #require(list.loadTask)
        await repository.waitForDelayedRequest()
        input.hold(-7.8, 5.76, seconds: 1)
        #expect(list.isLoading)
        #expect(list.gesture.presentation?.highlightedAction == nil)
        await repository.finishDelayedRequest(with: movies)
        await load.value
        let secondItem = try #require(list.pageItems.dropFirst().first)
        input.hold(0, 5.76, seconds: 2.1)
        #expect(input.selections.map(\.video.item.path) == [secondItem.path])
    }

    @Test("頭の動きでページとフォルダを移動し、全ページの順序で動画を選べる")
    func browseWithHeadMotion() async throws {
        let root = "/映画"
        let folder = directory("短編", in: root)
        let delayed = directory("未読", in: root)
        let movies = (1...8).map { movie("\($0).mp4", in: root) }
        let repository = DelayedFolderRepository(
            folders: [folder.path: [movie("短編.mp4", in: folder.path)]],
            delayedPath: delayed.path
        )
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: root)
        let list = browseList(
            connection: connection, path: root, items: Array(movies.prefix(6)) + [folder, delayed] + movies.suffix(2),
            makeBrowser: {
                FileBrowserViewModel(connection: connection, fileRepository: repository, startPath: $0)
            },
            resolveVideo: {
                Stereo3DList.Playback(item: $0, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        )
        let input = HeadInput(list: list)

        list.show()
        input.hold(0, 0, seconds: 60)
        #expect(list.page == 0)
        #expect(list.folderPath == root)
        #expect(list.gesture.mode == .list)
        #expect(input.selections.isEmpty)

        input.hold(7.8, 0, seconds: 1.6)
        #expect(list.page == 1)
        input.hold(-7.8, 5.76, seconds: 2.1)
        let firstLoad = try #require(list.loadTask)
        await firstLoad.value
        #expect(list.folderPath == folder.path)
        #expect(list.pageItems.map(\.path) == [folder.path + "/短編.mp4"])
        input.hold(-7.8, 5.76, seconds: 4)
        #expect(input.selections.isEmpty)

        input.openMenu()
        input.hold(0, 5.76, seconds: 1.6)
        #expect(list.folderPath == root)
        #expect(list.page == 0)

        input.openMenu()
        #expect(list.gesture.disabledActions.contains(.parentFolder))
        input.hold(0, 5.76, seconds: 4)
        #expect(list.folderPath == root)
        #expect(list.gesture.mode == .listMenu)

        // メニューで使った中央を引き継いで次のページへ移る。
        input.hold(0, 0, seconds: 2.1)
        input.hold(0, 0, seconds: 0.5)
        input.hold(7.8, 0, seconds: 1.6)
        input.hold(0, 5.76, seconds: 2.1)
        let oldLoad = try #require(list.loadTask)
        await repository.waitForDelayedRequest()
        #expect(list.isLoading)
        input.openMenu()
        input.hold(0, 5.76, seconds: 1.6)
        #expect(list.folderPath == root)
        await repository.finishDelayedRequest(with: [movie("遅れて取得.mp4", in: delayed.path)])
        await oldLoad.value
        #expect(list.folderPath == root)
        #expect(list.pageItems.map(\.path) == movies.prefix(6).map(\.path))

        input.hold(0, 0, seconds: 0.5)
        input.hold(7.8, 0, seconds: 1.6)
        #expect(list.page == 1)
        input.hold(7.8, 5.76, seconds: 2.1)
        let picked = try #require(input.selections.first)
        #expect(input.selections.count == 1)
        #expect(picked.videos.map { $0.item.path } == movies.map(\.path))
        #expect(picked.videos[picked.index].item.path == movies[6].path)
        #expect(picked.videos[picked.index - 1].item.path == movies[5].path)
        #expect(picked.videos[picked.index + 1].item.path == movies[7].path)

        list.markPlayed(picked, location: picked.video.location)
        list.show(returningTo: picked)
        #expect(list.page == 1)
        #expect(list.isMarked(movies[6]))
        #expect(!list.isMarked(movies[7]))
    }

    @Test("頭の動きだけでタブを送り、遅れた読み込みを無視し、再生後に同じリストとページに戻る")
    func changingTabsAndReturningAfterPlayback() async throws {
        let root = "/試作"
        let connection = RemoteConnection(displayName: "試作", serviceType: .smb, startPath: root)
        let delayed = DelayedResponse()
        let listID = MainTab.list(UUID())
        let names = (1...9).map { "\($0).mp4" }
        func video(_ item: DirectoryItem) -> Stereo3DList.Video {
            Stereo3DList.Video(item: item, connection: connection) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
        let browse = Stereo3DList.Browse(
            connection: connection, initialPath: root, initialItems: [movie("ブラウズ.mp4", in: root)],
            makeBrowser: { _ in nil }, resolveVideo: { await video($0).resolve() }
        )
        let list = Stereo3DList(
            tabs: [
                .init(id: .browse, title: "ブラウズ", content: .browse(browse)),
                .init(id: .history, title: "履歴", content: .videos(load: {
                    await delayed.request().map(video)
                })),
                .init(id: listID, title: "短編", content: .videos(load: {
                    names.map { video(movie($0, in: root)) }
                }))
            ],
            initialTab: .browse
        )
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.hold(7.8, 11.04, seconds: 2.1)
        #expect(list.tabID == .history)
        let historyLoad = try #require(list.loadTask)
        await delayed.waitForRequest()
        input.hold(7.8, 11.04, seconds: 1.7)
        #expect(list.tabID == .history)
        #expect(list.isLoading)
        input.hold(7.8, 11.04, seconds: 0.35)
        #expect(list.tabID == listID)
        let listLoad = try #require(list.loadTask)
        await listLoad.value
        await delayed.finish(with: [movie("遅れて取得.mp4", in: root)])
        await historyLoad.value
        #expect(list.tabID == listID)
        #expect(list.pageItems.map(\.name) == Array(names.prefix(6)))

        for _ in 0..<2 {
            input.move(to: [-7.8, -5.76])
            input.move(to: [-7.8, 11.04])
        }
        #expect(list.gesture.mode == .list)
        #expect(input.selections.isEmpty)
        input.hold(7.8, 0, seconds: 1.6)
        #expect(list.page == 1)
        input.hold(-7.8, 11.04, seconds: 0.3)
        input.move(to: [-7.8, 5.76])
        input.hold(-7.8, 5.76, seconds: 2.1)
        let selection = try #require(input.selections.first)
        #expect(input.selections.count == 1)
        #expect(selection.tab == listID)
        #expect(selection.video.item.name == names[6])
        #expect(selection.offset(by: -1)?.video.item.name == names[5])
        #expect(selection.offset(by: 1)?.video.item.name == names[7])
        list.markPlayed(selection, location: selection.video.location)
        list.show(returningTo: selection)
        #expect(list.tabID == listID)
        #expect(list.page == 1)
        #expect(list.pageItems.contains { $0.path == selection.video.item.path && list.isMarked($0) })
        list.suspend()
        list.resumeAfterBackground()
        await (try #require(list.loadTask)).value
        #expect(list.tabID == listID)
        #expect(list.page == 1)
        let marked = try #require(list.pageItems.first(where: { list.isMarked($0) }))
        #expect(marked.id != selection.video.item.id)
        #expect(marked.path == selection.video.item.path)
        input.hold(0, 0, seconds: 0.6)
        input.hold(-7.8, 11.04, seconds: 2.1)
        #expect(list.waitsForMenuAfterBackground)
        #expect(list.tabID == listID)
    }

    @Test("復帰後の中央より正面が上にずれても、2回のうなずきでメニューが開く", arguments: [0.0, 7.8], [11.0, 15.0, 20.0])
    func doubleNodAboveTheCenterAfterBackground(yaw: Double, pitch: Double) {
        let list = tabbedList()
        let input = HeadInput(list: list)
        list.show()
        list.suspend()
        list.resumeAfterBackground()
        input.hold(0, 0, seconds: 1)
        input.move(to: [yaw, pitch])
        input.hold(yaw, pitch, seconds: 1)
        for _ in 0..<2 {
            input.move(to: [yaw, pitch - 10])
            input.move(to: [yaw, pitch])
        }
        #expect(list.gesture.mode == .listMenu)
        #expect(!list.waitsForMenuAfterBackground)
    }

    @Test("正面が大きく上にずれたらタブを移さず、5秒で中央を取り直す")
    func lookingFarAboveTheTabsRecenters() {
        let list = tabbedList()
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.hold(7.8, 30, seconds: 5.6)
        #expect(list.tabID == .browse)
        #expect(list.gesture.presentation?.highlightedAction == nil)
        input.hold(15.6, 41.04, seconds: 2.1)
        #expect(list.tabID == .history)
    }

    @Test("一覧の上端の中央に2秒向けると一覧を閉じる", arguments: [false, true])
    func closingTheList(hasTabs: Bool) {
        let list = hasTabs ? tabbedList() : historyList(historyVideos(count: 6))
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.move(to: [0, 11.04])
        input.hold(0, 11.04, seconds: 1.5)
        #expect(!input.didExit)
        input.hold(0, 11.04, seconds: 0.6)
        #expect(input.didExit)
        #expect(input.selections.isEmpty)
    }

    @Test("ゴーグルをつけ直した直後は、2回うなずくまで一覧を閉じない")
    func closingTheListIsLockedAfterBackground() {
        let list = tabbedList()
        let input = HeadInput(list: list)
        list.show()
        list.suspend()
        list.resumeAfterBackground()
        input.hold(0, 0, seconds: 0.6)
        input.hold(0, 11.04, seconds: 3)
        #expect(!input.didExit)
    }

    private func tabbedList() -> Stereo3DList {
        Stereo3DList(
            tabs: [
                .init(id: .browse, title: "ブラウズ", content: .videos(initial: historyVideos(count: 6))),
                .init(id: .history, title: "履歴", content: .videos(initial: historyVideos(count: 6)))
            ],
            initialTab: .browse
        )
    }

    private func historyList(_ videos: [Stereo3DList.Video]) -> Stereo3DList {
        Stereo3DList(tabs: [.init(id: .history, title: "履歴", content: .videos(initial: videos))], initialTab: .history)
    }

    private func browseList(
        connection: RemoteConnection, path: String, items: [DirectoryItem],
        makeBrowser: @escaping (String) -> FileBrowserViewModel?,
        resolveVideo: @escaping @MainActor (DirectoryItem) async -> Stereo3DList.Playback
    ) -> Stereo3DList {
        let browse = Stereo3DList.Browse(
            connection: connection, initialPath: path, initialItems: items,
            makeBrowser: makeBrowser, resolveVideo: resolveVideo
        )
        return Stereo3DList(tabs: [.init(id: .browse, title: "ブラウズ", content: .browse(browse))], initialTab: .browse)
    }

    private func historyVideos(count: Int) -> [Stereo3DList.Video] {
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        return (1...count).map { index in
            let item = movie("\(index).mp4", in: connection.startPath)
            return Stereo3DList.Video(item: item, connection: connection) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
    }

    private func movie(_ name: String, in folder: String) -> DirectoryItem {
        DirectoryItem(name: name, path: folder + "/" + name, itemType: .video,
                      size: nil, modifiedAt: nil, createdAt: nil)
    }

    private func directory(_ name: String, in folder: String) -> DirectoryItem {
        DirectoryItem(name: name, path: folder + "/" + name, itemType: .directory,
                      size: nil, modifiedAt: nil, createdAt: nil)
    }

    @MainActor
    private final class HeadInput {
        let list: Stereo3DList
        var selections: [Stereo3DList.Selection] = []
        private(set) var didExit = false
        private var tick = 0
        private var pointing = SIMD2<Double>.zero

        init(list: Stereo3DList) { self.list = list }

        func hold(_ x: Double, _ y: Double, seconds: Double) {
            for _ in 0..<Int((seconds * 60).rounded()) { sample([x, y]) }
        }

        func openMenu() {
            move(to: .zero)
            hold(0, 0, seconds: 0.5)
            for _ in 0..<2 {
                move(to: [0, -10])
                move(to: .zero)
            }
            hold(0, 0, seconds: 0.6)
            #expect(list.gesture.mode == .listMenu)
        }

        func move(to target: SIMD2<Double>, ticks: Int = 18) {
            let start = pointing
            for step in 1...ticks {
                let fraction = (1 - cos(.pi * Double(step) / Double(ticks))) / 2
                sample(start + (target - start) * fraction)
            }
        }

        private func sample(_ target: SIMD2<Double>) {
            pointing = target
            tick += 1
            let right: SIMD3<Double> = [1, 0, 0]
            let up: SIMD3<Double> = [0, 1, 0]
            let attitude = simd_quatd(angle: -target.x * .pi / 180, axis: up)
                * simd_quatd(angle: target.y * .pi / 180, axis: right)
            switch list.update(attitude: attitude, screenRight: right, screenUp: up, time: Double(tick) / 60) {
            case .play(let selection): selections.append(selection)
            case .exit: didExit = true
            case .resumeVideo, nil: break
            }
        }
    }

    private final class DelayedFolderRepository: FileRepository {
        private let folders: [String: [DirectoryItem]]
        private let delayedPath: String?
        private let firstFailurePath: String?
        private let delay = DelayedResponse()
        private let fallback = MockFileRepository()

        init(folders: [String: [DirectoryItem]], delayedPath: String? = nil, firstFailurePath: String? = nil) {
            self.folders = folders
            self.delayedPath = delayedPath
            self.firstFailurePath = firstFailurePath
        }

        func listDirectory(at path: String) async throws -> [DirectoryItem] {
            if path == delayedPath { return await delay.request() }
            if path == firstFailurePath, await delay.consumeFirstFailure() { throw CocoaError(.fileReadUnknown) }
            return folders[path] ?? []
        }

        func waitForDelayedRequest() async { await delay.waitForRequest() }

        func finishDelayedRequest(with items: [DirectoryItem]) async { await delay.finish(with: items) }

        func fileExists(at path: String) async throws -> Bool { try await fallback.fileExists(at: path) }
        func download(from remotePath: String, to localURL: URL, progress: ((Double) -> Void)?) async throws {
            try await fallback.download(from: remotePath, to: localURL, progress: progress)
        }
        func upload(from localURL: URL, to remotePath: String, progress: ((Double) -> Void)?) async throws {
            try await fallback.upload(from: localURL, to: remotePath, progress: progress)
        }
        func createDirectory(at path: String) async throws { try await fallback.createDirectory(at: path) }
        func delete(at path: String) async throws { try await fallback.delete(at: path) }
        func deleteFile(inDirectory directoryPath: String, rawName: String) async throws {
            try await fallback.deleteFile(inDirectory: directoryPath, rawName: rawName)
        }
        func move(from sourcePath: String, to destinationPath: String) async throws {
            try await fallback.move(from: sourcePath, to: destinationPath)
        }
        func copy(from sourcePath: String, to destinationPath: String) async throws {
            try await fallback.copy(from: sourcePath, to: destinationPath)
        }
        func rename(at path: String, to newName: String) async throws { try await fallback.rename(at: path, to: newName) }
    }

    private actor DelayedResponse {
        private var pending: CheckedContinuation<[DirectoryItem], Never>?
        private var started: CheckedContinuation<Void, Never>?
        private var shouldFail = true

        func consumeFirstFailure() -> Bool {
            defer { shouldFail = false }
            return shouldFail
        }

        func request() async -> [DirectoryItem] {
            await withCheckedContinuation {
                pending = $0
                started?.resume()
                started = nil
            }
        }

        func waitForRequest() async {
            if pending == nil { await withCheckedContinuation { started = $0 } }
        }

        func finish(with items: [DirectoryItem]) {
            pending?.resume(returning: items)
            pending = nil
        }
    }
}
