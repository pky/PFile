@testable import PFile
import Foundation
import simd
import Testing

@MainActor
struct Stereo3DListTests {
    enum FolderRetry: CaseIterable {
        case closeMenu, menuTimeout, background
    }

    @Test("一覧の2番目と5番目を見比べてもメニューが開かず、中央から右上の動画を選べる", arguments: [false, true])
    func comparingTwoListItemsKeepsTheListCenter(startsBelow: Bool) {
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        let entries = (1...6).map { index in
            let item = movie("\(index).mp4", in: connection.startPath)
            return Stereo3DList.Video(item: item) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
        let list = Stereo3DList(history: entries)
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
        let list = Stereo3DList(history: historyVideos(count: 18))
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
        let list = Stereo3DList(history: historyVideos(count: 6))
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
            return Stereo3DList.Video(item: item) {
                .init(item: item, connection: connection, startPosition: 0, resumesPlayback: true)
            }
        }
        let list = Stereo3DList(history: entries)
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
        let list = Stereo3DList(
            connection: connection, initialFolder: .init(path: child.path, items: [firstMovie]),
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
        let firstLoad = try #require(list.folderLoadTask)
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
        let retry = try #require(list.folderLoadTask)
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
        let list = Stereo3DList(
            connection: connection, initialFolder: .init(path: root, items: [child]),
            makeBrowser: { FileBrowserViewModel(connection: connection, fileRepository: repository, startPath: $0) },
            resolveVideo: { .init(item: $0, connection: connection, startPosition: 0, resumesPlayback: true) }
        )
        let input = HeadInput(list: list)
        list.show()
        input.hold(0, 0, seconds: 0.6)
        input.hold(-7.8, 5.76, seconds: 2.1)
        let load = try #require(list.folderLoadTask)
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
        let list = Stereo3DList(
            connection: connection,
            initialFolder: .init(path: root, items: Array(movies.prefix(6)) + [folder, delayed] + movies.suffix(2)),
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
        let firstLoad = try #require(list.folderLoadTask)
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
        let oldLoad = try #require(list.folderLoadTask)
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

        list.markPlayed(picked)
        list.show(returningTo: picked)
        #expect(list.page == 1)
        #expect(list.isMarked(movies[6]))
        #expect(!list.isMarked(movies[7]))
    }

    private func historyVideos(count: Int) -> [Stereo3DList.Video] {
        let connection = RemoteConnection(displayName: "映画", serviceType: .smb, startPath: "/映画")
        return (1...count).map { index in
            let item = movie("\(index).mp4", in: connection.startPath)
            return Stereo3DList.Video(item: item) {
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
            if case .play(let selection) = list.update(
                attitude: attitude, screenRight: right, screenUp: up, time: Double(tick) / 60
            ) {
                selections.append(selection)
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
