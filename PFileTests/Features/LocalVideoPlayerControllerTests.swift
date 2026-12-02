@testable import PFile
import MobileVLCKit
import XCTest

@MainActor
final class LocalVideoPlayerControllerTests: XCTestCase {
    func test_load_retiresPreviousMediaWithoutRetiringPlayer() throws {
        let keeper = VLCResourceRetirement(now: { 0 }, schedulesPolling: false)
        let controller = LocalVideoPlayerController(resourceRetirement: keeper)
        defer { controller.stop() }
        let previousMedia = VLCMedia(url: makeMissingVideoURL())
        controller.player.media = previousMedia
        let nextURL = makeMissingVideoURL()

        controller.load(url: nextURL)

        let nextMedia: VLCMedia = try XCTUnwrap(controller.player.media)
        XCTAssertEqual(nextMedia.url, nextURL)
        XCTAssertTrue(keeper.isRetaining(previousMedia))
        XCTAssertFalse(keeper.isRetaining(nextMedia))
        XCTAssertFalse(keeper.isRetaining(controller.player))
        XCTAssertEqual(keeper.retainedEntryCount, 1)
    }

    func test_stop_detachesAndRetiresMedia() {
        let keeper = VLCResourceRetirement(now: { 0 }, schedulesPolling: false)
        let controller = LocalVideoPlayerController(resourceRetirement: keeper)
        let media = VLCMedia(url: makeMissingVideoURL())
        controller.player.media = media

        controller.stop()

        XCTAssertTrue(keeper.isRetaining(media))
        XCTAssertFalse(keeper.isRetaining(controller.player))
        XCTAssertEqual(keeper.retainedEntryCount, 1)
        XCTAssertNil(controller.player.media)
    }

    func test_deinit_retiresPlayerAndAttachedMediaInSameEntry() {
        let keeper = VLCResourceRetirement(now: { 0 }, schedulesPolling: false)
        let media = VLCMedia(url: makeMissingVideoURL())
        let player: VLCMediaPlayer
        do {
            let controller = LocalVideoPlayerController(resourceRetirement: keeper)
            player = controller.player
            player.media = media
        }

        XCTAssertTrue(keeper.isRetaining(player))
        XCTAssertTrue(keeper.isRetaining(media))
        XCTAssertEqual(keeper.retainedEntryCount, 1)
    }

    func test_deinit_retiresPlayerWithoutAttachedMedia() {
        let keeper = VLCResourceRetirement(now: { 0 }, schedulesPolling: false)
        let player: VLCMediaPlayer
        do {
            let controller = LocalVideoPlayerController(resourceRetirement: keeper)
            player = controller.player
        }

        XCTAssertTrue(keeper.isRetaining(player))
        XCTAssertEqual(keeper.retainedEntryCount, 1)
    }

    private func makeMissingVideoURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
    }
}
