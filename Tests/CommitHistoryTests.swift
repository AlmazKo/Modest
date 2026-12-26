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
        let index = Git.Reference(kind: .local, name: "feature/index", id: "d")
        sidebar.install([index, local, remote, tag], current: local.name)
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let tree = try XCTUnwrap(scroll.documentView as? TreeOutlineView)
        XCTAssertEqual(tree.numberOfRows, 9)
        XCTAssertEqual(tree.level(forRow: 4), 3)
        XCTAssertEqual(tree.indentationPerLevel, TreeIcon.indent)
        XCTAssertEqual(tree.rowHeight, ceil(Settings.treeSize * 1.2) + CGFloat(Settings.treeSpacing))
        let feature = try XCTUnwrap(tree.item(atRow: 2))
        tree.selectRowIndexes([2], byExtendingSelection: false)
        tree.onReturn?()
        XCTAssertFalse(tree.isItemExpanded(feature))
        XCTAssertEqual(tree.numberOfRows, 6)
        XCTAssertNil(sidebar.selection)
        tree.onReturn?()
        XCTAssertTrue(tree.isItemExpanded(feature))
        var changes = 0
        sidebar.onSelect = { changes += 1 }
        tree.selectRowIndexes([4], byExtendingSelection: false)
        XCTAssertEqual(sidebar.selection, local)
        XCTAssertEqual(changes, 1)
        sidebar.select(remote)
        XCTAssertEqual(sidebar.selection, remote)
        XCTAssertGreaterThan(tree.selectedRow, 0)
        sidebar.grouped = false
        XCTAssertEqual(tree.numberOfRows, 8)
        XCTAssertEqual(tree.selectedRow, 5)
        XCTAssertEqual(changes, 2)
        let search = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSSearchField }.first)
        search.stringValue = "origin/feature"
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(tree.numberOfRows, 3)
        XCTAssertEqual(tree.selectedRow, 2)
        search.stringValue = ""
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(tree.selectedRow, 5)
        tree.selectRowIndexes([0], byExtendingSelection: false)
        XCTAssertNil(sidebar.selection)
        XCTAssertEqual(changes, 3)
    }

    @MainActor func testBranchSpeedSearchUsesVisibleTreeRows() throws {
        let local = Git.Reference(kind: .local, name: "feature/editor/theme", id: "a")
        let remote = Git.Reference(kind: .remote, name: "origin/feature/editor/theme", id: "b")
        let sidebar = HistorySidebar(frame: NSRect(x: 0, y: 0, width: 180, height: 420))
        sidebar.install([local, remote], current: local.name)
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let tree = try XCTUnwrap(scroll.documentView as? TreeOutlineView)
        let popup = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? SearchPopup }.first)
        func press(_ text: String, _ key: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                       windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                                       isARepeat: false, keyCode: key))
            tree.keyDown(with: event)
        }
        try press("t", 17)
        try press("h", 4)
        XCTAssertEqual(sidebar.selection, local)
        XCTAssertFalse(popup.isHidden)
        try press("\u{1B}", 53)
        XCTAssertTrue(popup.isHidden)
        XCTAssertEqual(sidebar.selection, local)
    }
}
