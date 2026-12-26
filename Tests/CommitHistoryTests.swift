import XCTest
@testable import Modest

final class CommitHistoryTests: XCTestCase {
    private func commit(_ id: String, _ parents: String...) -> Git.Commit {
        Git.Commit(id: id, parents: parents, date: "", time: "", timestamp: .distantPast, author: "", subject: id, position: nil)
    }

    func testMergeAndConvergenceAcrossPageBoundary() {
        var graph = HistoryGraph()
        let merge = commit("merge", "one", "two")
        graph.append(merge, firstParent: false, filtered: false, labelled: true)
        XCTAssertEqual(merge.parent, "one")
        XCTAssertTrue(graph.rows[0].merge)
        XCTAssertEqual(graph.rows[0].outgoing, [0, 1])
        for item in [commit("two", "base"), commit("one", "base"), commit("base")] {
            graph.append(item, firstParent: false, filtered: false, labelled: false)
        }
        XCTAssertEqual(graph.rows[1].through, [0])
        XCTAssertEqual(graph.rows[2].outgoing, [graph.rows[3].lane])
        XCTAssertTrue(graph.rows[3].incoming)
        XCTAssertTrue(graph.rows[3].outgoing.isEmpty)
        XCTAssertEqual(graph.colors, ["merge": 0])
    }

    func testFilteredResultsDoNotInventParentEdges() {
        var graph = HistoryGraph()
        graph.append(commit("a", "missing"), firstParent: false, filtered: true, labelled: false)
        graph.append(commit("b", "c"), firstParent: false, filtered: true, labelled: false)
        XCTAssertTrue(graph.rows.allSatisfy { $0.outgoing.isEmpty && !$0.incoming })
        var first = HistoryGraph()
        first.append(commit("a", "b", "c"), firstParent: true, filtered: false, labelled: false)
        XCTAssertEqual(first.rows[0].outgoing, [0])
    }

    func testWideHistoryKeepsOverflowMarkersOffActiveLines() throws {
        var graph = HistoryGraph()
        for i in 0...HistoryGraph.maxLanes {
            graph.append(commit("tip-\(i)", "parent-\(i)"), firstParent: false, filtered: false, labelled: false)
        }
        let last = try XCTUnwrap(graph.rows.last)
        XCTAssertEqual(last.lane, graph.width - 1)
        XCTAssertFalse(last.through.contains(last.lane))
    }

    @MainActor func testNestedRefsStayIndependentAndFilterByFullName() throws {
        let local = Git.Reference(kind: .local, name: "feature/editor/theme", id: "a")
        let remote = Git.Reference(kind: .remote, name: "origin/feature/editor/theme", id: "b")
        let tag = Git.Reference(kind: .tag, name: "v1.0", id: "c")
        let sidebar = HistorySidebar(frame: NSRect(x: 0, y: 0, width: 180, height: 420))
        sidebar.install([local, remote, tag], current: local.name)
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        XCTAssertEqual(table.numberOfRows, 8)
        table.selectRowIndexes([2], byExtendingSelection: false)
        table.sendAction(table.action, to: table.target)
        XCTAssertEqual(table.numberOfRows, 6)
        sidebar.select(remote)
        XCTAssertEqual(sidebar.selection, remote)
        XCTAssertGreaterThan(table.selectedRow, 0)
        sidebar.grouped = false
        XCTAssertEqual(table.numberOfRows, 7)
        let search = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSSearchField }.first)
        search.stringValue = "origin/feature"
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertEqual(table.selectedRow, 2)
    }
}
