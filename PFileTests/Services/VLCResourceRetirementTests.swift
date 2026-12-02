@testable import PFile
import CoreFoundation
import XCTest

@MainActor
final class VLCResourceRetirementTests: XCTestCase {

    func test_releaseEligibleEntries_keepsQuiescentEntryUntilMinimumHold() {
        var now: CFAbsoluteTime = 0
        let keeper = VLCResourceRetirement(now: { now }, schedulesPolling: false)
        weak var object: NSObject?
        autoreleasepool {
            let resource = NSObject()
            object = resource
            keeper.retire(objects: [resource], isQuiescent: { true }, reason: "test")
        }

        now = 1.9
        keeper.releaseEligibleEntries()
        XCTAssertNotNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 1)

        now = 2.0
        keeper.releaseEligibleEntries()
        XCTAssertNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 0)
    }

    func test_releaseEligibleEntries_forcesReleaseAtMaximumHold() {
        var now: CFAbsoluteTime = 0
        let keeper = VLCResourceRetirement(now: { now }, schedulesPolling: false)
        weak var object: NSObject?
        autoreleasepool {
            let resource = NSObject()
            object = resource
            keeper.retire(objects: [resource], isQuiescent: { false }, reason: "test")
        }

        now = 2.0
        keeper.releaseEligibleEntries()
        XCTAssertNotNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 1)

        now = 9.9
        keeper.releaseEligibleEntries()
        XCTAssertNotNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 1)

        now = 10.0
        keeper.releaseEligibleEntries()
        XCTAssertNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 0)
    }

    func test_releaseEligibleEntries_reevaluatesQuiescence() {
        var now: CFAbsoluteTime = 0
        var isQuiescent = false
        let keeper = VLCResourceRetirement(now: { now }, schedulesPolling: false)
        weak var object: NSObject?
        autoreleasepool {
            let resource = NSObject()
            object = resource
            keeper.retire(objects: [resource], isQuiescent: { isQuiescent }, reason: "test")
        }

        now = 5.0
        keeper.releaseEligibleEntries()
        XCTAssertNotNil(object)

        isQuiescent = true
        keeper.releaseEligibleEntries()
        XCTAssertNil(object)
        XCTAssertEqual(keeper.retainedEntryCount, 0)
    }

    func test_releaseEligibleEntries_usesEachEntriesRetirementTime() {
        var now: CFAbsoluteTime = 0
        let keeper = VLCResourceRetirement(now: { now }, schedulesPolling: false)
        weak var first: NSObject?
        weak var second: NSObject?
        autoreleasepool {
            let resource = NSObject()
            first = resource
            keeper.retire(objects: [resource], isQuiescent: { true }, reason: "test")
        }
        now = 1.0
        autoreleasepool {
            let resource = NSObject()
            second = resource
            keeper.retire(objects: [resource], isQuiescent: { true }, reason: "test")
        }
        XCTAssertEqual(keeper.retainedEntryCount, 2)

        now = 2.0
        keeper.releaseEligibleEntries()
        XCTAssertNil(first)
        XCTAssertNotNil(second)
        XCTAssertEqual(keeper.retainedEntryCount, 1)

        now = 3.0
        keeper.releaseEligibleEntries()
        XCTAssertNil(second)
        XCTAssertEqual(keeper.retainedEntryCount, 0)
    }

    func test_releaseEligibleEntries_releasesAllObjectsInAnEntryTogether() {
        var now: CFAbsoluteTime = 0
        let keeper = VLCResourceRetirement(now: { now }, schedulesPolling: false)
        weak var first: NSObject?
        weak var second: NSObject?
        autoreleasepool {
            let firstResource = NSObject()
            let secondResource = NSObject()
            first = firstResource
            second = secondResource
            XCTAssertFalse(keeper.isRetaining(firstResource))
            keeper.retire(objects: [firstResource, secondResource], isQuiescent: { true }, reason: "test")
            XCTAssertTrue(keeper.isRetaining(firstResource))
            XCTAssertTrue(keeper.isRetaining(secondResource))
            XCTAssertFalse(keeper.isRetaining(NSObject()))
        }

        now = 1.9
        keeper.releaseEligibleEntries()
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertEqual(keeper.retainedEntryCount, 1)

        now = 2.0
        keeper.releaseEligibleEntries()
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertEqual(keeper.retainedEntryCount, 0)
    }

    func test_retire_withoutVLCObjects_leavesEntriesUnchanged() {
        let keeper = VLCResourceRetirement(now: { 0 }, schedulesPolling: false)

        keeper.retire(player: nil, media: [], thumbnailer: nil, reason: "test")
        XCTAssertEqual(keeper.retainedEntryCount, 0)

        weak var object: NSObject?
        autoreleasepool {
            let resource = NSObject()
            object = resource
            keeper.retire(objects: [resource], isQuiescent: { true }, reason: "test")
        }
        keeper.retire(player: nil, media: [], thumbnailer: nil, reason: "test")
        XCTAssertEqual(keeper.retainedEntryCount, 1)
        XCTAssertNotNil(object)
    }
}
