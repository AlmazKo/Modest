import XCTest
@testable import Modest

final class NavigationHistoryTests: XCTestCase {
    typealias Place = NavigationHistory.Place

    private func place(_ name: String? = nil, line: Int = 0, col: Int = 0) -> Place {
        Place(url: name.map { URL(fileURLWithPath: "/" + $0) }, documentID: UUID(), pos: Pos(line, col))
    }

    func testSameFileAndLineKeepLatestColumnAcrossVisits() {
        let history = NavigationHistory()
        let older = place("older"), latest = place("file", col: 5)
        history.note(older)
        history.note(place("file", col: 2))
        history.note(latest)
        var visits = [Place]()
        history.travel(back: true, from: place("current")) { visits.append($0); return .opened }
        history.travel(back: true, from: latest) { visits.append($0); return .opened }
        XCTAssertEqual(visits, [latest, older])
    }

    func testSkipMissingRetryCancelledAndIgnoreNestedTabChanges() {
        let history = NavigationHistory()
        let saved = place("saved"), deleted = place("deleted"), current = place("current")
        history.note(saved)
        history.note(deleted)
        var visits = [Place]()
        history.travel(back: true, from: current) {
            visits.append($0)
            return $0 == deleted ? .missing : .cancelled
        }
        history.travel(back: true, from: current) {
            history.note(deleted)
            visits.append($0)
            return .opened
        }
        history.travel(back: false, from: saved) { visits.append($0); return .opened }
        XCTAssertEqual(visits, [deleted, saved, saved, current])
    }

    func testUntitledDocumentsStayDistinctAndNewJumpClearsForward() {
        let history = NavigationHistory()
        let a = place(), b = place()
        history.note(a)
        history.note(b)
        var visits = [Place]()
        history.travel(back: true, from: place()) { visits.append($0); return .opened }
        history.travel(back: true, from: b) { visits.append($0); return .opened }
        XCTAssertEqual(visits, [b, a])
        history.note(place())
        history.travel(back: false, from: a) { _ in XCTFail("Stale forward entry"); return .opened }
    }

    @MainActor func testHistoryDoesNotKeepClosedDocumentAlive() {
        let history = NavigationHistory()
        weak var closed: Doc?
        autoreleasepool {
            let doc = Doc()
            closed = doc
            history.note(Place(url: nil, documentID: doc.id, pos: Pos(0, 0)))
            doc.discard()
        }
        XCTAssertNil(closed)
        withExtendedLifetime(history) {}
    }
}
