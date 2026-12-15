import XCTest
@testable import Modest

final class RetentionTests: XCTestCase {
    func testSwitchingFoldersReleasesLastIndex() {
        let queue = DispatchQueue(label: "test.folder.switch")
        let cache = ProjectCache<NSObject>(queue: queue)
        let a = URL(fileURLWithPath: "/a")
        let b = URL(fileURLWithPath: "/b")
        weak var previous: NSObject?
        queue.sync {
            previous = cache.value(for: a) { _ in NSObject() }
            XCTAssertNotNil(previous)
            let cached = cache.value(for: a) { _ in XCTFail("Rebuilt a fresh index"); return NSObject() }
            XCTAssertTrue(previous === cached)
        }
        queue.sync {
            XCTAssertNotNil(previous)
            _ = cache.value(for: b) { _ in NSObject() }
            XCTAssertNil(previous)
        }
    }

    func testIdleCacheReleasesIndexWithoutAnotherLookup() {
        final class Index {
            let released: XCTestExpectation
            init(_ released: XCTestExpectation) { self.released = released }
            deinit { released.fulfill() }
        }
        let queue = DispatchQueue(label: "test.folder.expiry")
        let cache = ProjectCache<Index>(queue: queue, lifetime: .milliseconds(10))
        let released = expectation(description: "Idle index released")
        queue.sync {
            _ = cache.value(for: URL(fileURLWithPath: "/a")) { _ in Index(released) }
        }
        withExtendedLifetime(cache) { wait(for: [released], timeout: 2) }
    }

    func testRecentFilesAndFoldersStayBoundedAndPreservePosition() {
        var state = State()
        for i in 0...max(State.fileHistoryLimit, State.folderHistoryLimit) {
            state.note(file: "file-\(i)", line: i)
            state.note(folder: "folder-\(i)")
        }
        state.note(file: "file-2")
        XCTAssertEqual(state.files.count, State.fileHistoryLimit)
        XCTAssertEqual(state.folders.count, State.folderHistoryLimit)
        XCTAssertEqual(state.files.first?.line, 2)
        XCTAssertNil(state.place(of: "file-0"))
        XCTAssertEqual(state.lastFolder, state.folders.first)
    }
}
