import XCTest
@testable import Modest

final class CommitHistoryTests: XCTestCase {
    private func commit(_ id: String, _ parents: String...) -> Git.Commit {
        Git.Commit(id: id, parents: parents, date: "", time: "", timestamp: .distantPast, author: "", email: "", subject: id, position: nil)
    }

    func testMergeAndConvergenceAcrossPageBoundary() {
        var graph = HistoryGraph()
        let merge = commit("merge", "one", "two")
        graph.append(merge, filtered: false, labelled: true)
        XCTAssertEqual(merge.parent, "one")
        XCTAssertTrue(graph.rows[0].merge)
        XCTAssertEqual(graph.rows[0].outgoing, [0, 1])
        for item in [commit("two", "base"), commit("one", "base"), commit("base")] {
            graph.append(item, filtered: false, labelled: false)
        }
        XCTAssertEqual(graph.rows[1].through, [0])
        XCTAssertEqual(graph.rows[2].outgoing, [graph.rows[3].lane])
        XCTAssertTrue(graph.rows[3].incoming)
        XCTAssertTrue(graph.rows[3].outgoing.isEmpty)
        XCTAssertEqual(graph.colors, ["merge": 0])
    }

    func testMainKeepsFirstLaneWhenFeatureReachesSharedBaseFirst() {
        var graph = HistoryGraph(primary: "main")
        for item in [commit("feature", "base"), commit("main", "prior", "side"),
                     commit("side", "base"), commit("prior", "base"), commit("base", "root"), commit("root")] {
            graph.append(item, filtered: false, labelled: true)
        }
        XCTAssertEqual(graph.rows.map(\.lane), [1, 0, 2, 0, 0, 0])
        XCTAssertTrue(graph.rows[0].through.isEmpty)
        XCTAssertFalse(graph.rows[1].incoming)
        XCTAssertEqual(graph.rows[1].outgoing, [0, 2])
        XCTAssertEqual(graph.rows[3].outgoing, [0])
        XCTAssertEqual(graph.rows[4].joining, 1)
        XCTAssertTrue(graph.rows[4].through.isEmpty)
        XCTAssertEqual(graph.rows[1].track(0), graph.rows[5].track(0))
        XCTAssertEqual(graph.colors["base"], 0)
    }

    func testFeatureForkingDirectlyFromMainDoesNotStealItsLane() {
        var graph = HistoryGraph(primary: "main")
        for item in [commit("a", "main"), commit("b", "main"), commit("main", "base"), commit("base")] {
            graph.append(item, filtered: false, labelled: false)
        }
        XCTAssertEqual(graph.rows[0].outgoing, [0])
        XCTAssertEqual(graph.rows[1].through, [0])
        XCTAssertEqual(graph.rows[2].lane, 0)
        XCTAssertTrue(graph.rows[2].incoming)
        XCTAssertEqual(graph.rows[0].lane, graph.rows[1].lane)
        XCTAssertNotEqual(graph.rows[0].track(1), graph.rows[1].track(1))
    }

    @MainActor func testLongLineGetsTwoClickableEndsOnlyAfterParentLoads() throws {
        var graph = HistoryGraph()
        graph.append(commit("tip", "base"), filtered: false, labelled: true)
        for i in 1...Git.historyPage {
            graph.append(commit("unrelated-\(i)"), filtered: false, labelled: false)
        }
        XCTAssertTrue(graph.rows[1].jumps.isEmpty)
        XCTAssertEqual(graph.rows[1].through, [0])
        graph.append(commit("base"), filtered: false, labelled: false)
        let cell = CommitCell()
        cell.frame = NSRect(x: 0, y: 0, width: 600, height: 27)
        func show(_ index: Int) {
            cell.configure(graph.rows[index], lanes: graph.width, head: false, refs: [], showTagNames: false, selected: false)
            cell.layoutSubtreeIfNeeded()
        }
        show(1)
        let down = try XCTUnwrap(cell.hitGraph(cell.center(of: 0)))
        XCTAssertEqual(cell.jumpButtons.first?.tag, Git.historyPage + 1)
        XCTAssertNotEqual(cell.hitGraph(cell.center(of: 1)), down)
        show(2)
        XCTAssertNil(cell.hitGraph(cell.center(of: 0)))
        show(Git.historyPage)
        let up = try XCTUnwrap(cell.hitGraph(cell.center(of: 0)))
        XCTAssertEqual(cell.jumpButtons.first?.tag, 0)
        XCTAssertEqual(up, down)
    }

    func testFoldsNeverSkipAJunction() {
        var graph = HistoryGraph()
        graph.append(commit("tip", "base"), filtered: false, labelled: false)
        for i in 1...HistoryGraph.foldThreshold {
            let item = i == 6 ? commit("fork", "base") : commit("unrelated-\(i)")
            graph.append(item, filtered: false, labelled: false)
        }
        graph.append(commit("base"), filtered: false, labelled: false)
        XCTAssertTrue(graph.rows.allSatisfy { $0.jumps.isEmpty })
        XCTAssertEqual(graph.rows[6].through, [0])
        XCTAssertEqual(graph.rows[6].outgoing, [0])
    }

    @MainActor func testHoverOnlyThickensTheTrackedLine() throws {
        let cell = CommitCell()
        cell.frame = NSRect(x: 0, y: 0, width: 600, height: 28)
        let row = HistoryGraph.Row(lane: 0, through: [1], incoming: true, outgoing: [0], merge: false)
        cell.configure(row, lanes: 2, head: false, refs: [], showTagNames: false, selected: true)
        cell.layoutSubtreeIfNeeded()
        func snapshot() throws -> NSBitmapImageRep {
            let image = try XCTUnwrap(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: image)
            return image
        }
        let idle = try snapshot()
        cell.focus = row.track(0)
        let hover = try snapshot()
        let scale = idle.pixelsHigh / 28
        func alpha(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(image.colorAt(x: (x + 1) * scale - 1, y: y * scale)).alphaComponent
        }
        XCTAssertGreaterThan(try alpha(hover, 20, 4), try alpha(idle, 20, 4))
        for (x, y) in [(26, 14), (32, 4), (120, 14)] {
            XCTAssertEqual(try alpha(hover, x, y), try alpha(idle, x, y))
        }
    }

    @MainActor func testArcLeavesTwoGapsOnCrossedLaneAndNoneAtJunction() throws {
        for (from, to) in [(0, 2), (2, 0)] {
            let cell = CommitCell()
            cell.frame = NSRect(x: 0, y: 0, width: 600, height: 28)
            let row = HistoryGraph.Row(lane: from, through: [1, to], incoming: true, outgoing: [to], merge: false)
            cell.configure(row, lanes: 3, head: false, refs: [], showTagNames: false, selected: false)
            cell.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
            cell.cacheDisplay(in: cell.bounds, to: image)
            let scale = image.pixelsHigh / 28
            func gaps(on lane: Int) throws -> Int {
                let x = (20 + 12 * lane) * scale
                var count = 0, inGap = false
                for y in 0..<image.pixelsHigh {
                    let transparent = try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent < 0.4
                    if transparent && !inGap { count += 1 }
                    inGap = transparent
                }
                return count
            }
            XCTAssertEqual(try gaps(on: 1), 2)
            XCTAssertEqual(try gaps(on: to), 0)
        }
    }

    func testCrossingsExcludeAdjacentAndHiddenLanes() {
        let row = HistoryGraph.Row(lane: 1, through: [0, 2, 3], incoming: true, outgoing: [0, 2, 4], merge: true)
        XCTAssertFalse(row.crossesThroughLane(to: 0))
        XCTAssertFalse(row.crossesThroughLane(to: 2))
        XCTAssertTrue(row.crossesThroughLane(to: 4))
        XCTAssertFalse(row.crossesThroughLane(to: HistoryGraph.maxLanes))
    }

    func testFilteredResultsDoNotInventParentEdges() {
        var graph = HistoryGraph()
        graph.append(commit("a", "missing"), filtered: true, labelled: false)
        graph.append(commit("b", "c"), filtered: true, labelled: false)
        XCTAssertTrue(graph.rows.allSatisfy { $0.outgoing.isEmpty && !$0.incoming })
    }

    func testWideHistoryKeepsOverflowMarkersOffActiveLines() throws {
        var graph = HistoryGraph()
        for i in 0...HistoryGraph.maxLanes {
            graph.append(commit("tip-\(i)", "parent-\(i)"), filtered: false, labelled: false)
        }
        let last = try XCTUnwrap(graph.rows.last)
        XCTAssertEqual(last.lane, graph.width - 1)
        XCTAssertFalse(last.through.contains(last.lane))
    }

    @MainActor func testTagStackKeepsAccessibleNamesWithoutTooltips() {
        let labels = CommitRefs()
        let branch = Git.Reference(kind: .local, name: "feature/search", id: "a")
        let tags = (1...5).map { Git.Reference(kind: .tag, name: "v1.\($0)", id: "a") }
        labels.configure([tags[0]], lane: 0, showTagNames: false)
        let single = labels.iconWidth
        XCTAssertGreaterThan(single, 0)
        XCTAssertEqual(labels.preferredWidth, single)
        labels.configure(Array(tags.prefix(3)), lane: 0, showTagNames: false)
        let stacked = labels.iconWidth
        XCTAssertGreaterThan(stacked, single)
        labels.configure(tags, lane: 0, showTagNames: false)
        XCTAssertEqual(labels.preferredWidth, stacked)
        labels.configure(tags + [branch], lane: 0, showTagNames: false)
        let withBranch = labels.preferredWidth
        XCTAssertGreaterThan(withBranch, labels.iconWidth)
        XCTAssertNil(labels.toolTip)
        XCTAssertEqual(labels.accessibilityLabel(), (tags + [branch]).map(\.name).joined(separator: "\n"))
        labels.configure(tags + [branch], lane: 0, showTagNames: true)
        XCTAssertGreaterThan(labels.preferredWidth, withBranch)
        labels.configure([], lane: 0, showTagNames: true)
        XCTAssertEqual(labels.preferredWidth, 0)
        XCTAssertNil(labels.toolTip)
    }

    @MainActor func testRefsDoNotIndentSubjectsAndSelectedMergesRegainContrast() {
        let cell = CommitCell()
        cell.frame = NSRect(x: 0, y: 0, width: 600, height: 27)
        cell.name.stringValue = "Update the sidebar"
        cell.detail.stringValue = "Mia Chen"
        cell.side.stringValue = "26.12 09:26"
        let ref = Git.Reference(kind: .local, name: "main", id: "a")
        var graph = HistoryGraph()
        graph.append(commit("a", "b", "c"), filtered: false, labelled: true)
        graph.append(commit("b", "c"), filtered: false, labelled: false)
        cell.configure(graph.rows[0], lanes: 2, head: false, refs: [ref], showTagNames: false, selected: false)
        cell.layoutSubtreeIfNeeded()
        let start = cell.name.frame.minX
        XCTAssertLessThan(cell.name.frame.maxX, cell.labels.frame.minX)
        XCTAssertLessThan(cell.labels.frame.maxX, cell.detail.frame.minX)
        XCTAssertEqual(cell.name.textColor, HistoryGraph.mergeText)
        cell.updateInk(selected: true)
        XCTAssertEqual(cell.name.textColor, .labelColor)
        cell.configure(graph.rows[1], lanes: 2, head: false, refs: [], showTagNames: false, selected: false)
        cell.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.name.frame.minX, start)
        XCTAssertEqual(cell.name.textColor, .labelColor)
        XCTAssertTrue(cell.labels.isHidden)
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
        XCTAssertEqual(tree.numberOfRows, 8)
        XCTAssertEqual(tree.level(forRow: 3), 3)
        let branch = try XCTUnwrap(tree.view(atColumn: 0, row: 3, makeIfNecessary: true) as? FileCell)
        XCTAssertNil(branch.toolTip)
        XCTAssertEqual(branch.accessibilityLabel(), local.name)
        XCTAssertFalse(branch.subviews.compactMap { $0 as? NSTextField }.contains { $0.allowsExpansionToolTips })
        XCTAssertEqual(tree.indentationPerLevel, TreeIcon.indent)
        XCTAssertEqual(tree.rowHeight, ceil(Settings.treeSize * 1.2) + CGFloat(Settings.treeSpacing))
        let feature = try XCTUnwrap(tree.item(atRow: 1))
        tree.selectRowIndexes([1], byExtendingSelection: false)
        tree.onReturn?()
        XCTAssertFalse(tree.isItemExpanded(feature))
        XCTAssertEqual(tree.numberOfRows, 5)
        XCTAssertNil(sidebar.selection)
        tree.onReturn?()
        XCTAssertTrue(tree.isItemExpanded(feature))
        var changes = 0
        sidebar.onSelect = { changes += 1 }
        tree.selectRowIndexes([3], byExtendingSelection: false)
        XCTAssertEqual(sidebar.selection, local)
        XCTAssertEqual(changes, 1)
        sidebar.select(remote)
        XCTAssertEqual(sidebar.selection, remote)
        XCTAssertGreaterThan(tree.selectedRow, 0)
        sidebar.grouped = false
        XCTAssertEqual(tree.numberOfRows, 7)
        XCTAssertEqual(tree.selectedRow, 4)
        XCTAssertEqual(changes, 2)
        let search = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSSearchField }.first)
        search.stringValue = "origin/feature"
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(tree.numberOfRows, 2)
        XCTAssertEqual(tree.selectedRow, 1)
        search.stringValue = ""
        sidebar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
        XCTAssertEqual(tree.selectedRow, 4)
        let all = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSButton }.first { $0.title == String(localized: .gitAllBranches) })
        all.performClick(nil)
        XCTAssertNil(sidebar.selection)
        XCTAssertEqual(tree.selectedRow, -1)
        XCTAssertEqual(changes, 3)
    }

    @MainActor func testPinnedControlsStayAboveCompactTree() throws {
        let sidebar = HistorySidebar(frame: NSRect(x: 0, y: 0, width: 180, height: 240))
        let refs = (0..<80).map { Git.Reference(kind: .local, name: "work/branch-\($0)", id: String($0)) }
        sidebar.install(refs, current: refs[0].name)
        sidebar.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
        let tree = try XCTUnwrap(scroll.documentView as? TreeOutlineView)
        let height = tree.rowHeight
        sidebar.compact = true
        sidebar.layoutSubtreeIfNeeded()
        XCTAssertLessThan(tree.indentationPerLevel, TreeIcon.indent)
        XCTAssertLessThanOrEqual(tree.rowHeight, height)
        let controls = sidebar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        XCTAssertEqual(controls.count, 2)
        let frames = controls.map(\.frame)
        tree.scrollRowToVisible(tree.numberOfRows - 1)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        XCTAssertEqual(controls.map(\.frame), frames)
        XCTAssertTrue(controls.allSatisfy { $0.frame.midY < scroll.frame.minY })
    }

    @MainActor func testShortCommitDate() {
        XCTAssertEqual(CommitHistory.shortDate("2026-03-07", year: false), "07.03")
        XCTAssertEqual(CommitHistory.shortDate("2025-12-31", year: true), "31.12.25")
    }

    @MainActor func testPopupDragUsesCardCornerAndRespectsMinimum() throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let panel = Popup.Panel(size: NSSize(width: 450, height: 290))
        panel.content = NSView()
        panel.place(NSRect(x: screen.midX - 225, y: screen.midY - 145, width: 450, height: 290))
        var saved: NSSize?
        panel.enableResizing(minimum: NSSize(width: 360, height: 216)) { saved = $0 }
        let root = try XCTUnwrap(panel.contentView)
        let card = try XCTUnwrap(panel.content)
        let edge = card.convert(NSPoint(x: card.bounds.maxX, y: 0), to: root)
        let handle = try XCTUnwrap(root.hitTest(edge))
        XCTAssertFalse(handle === root.hitTest(NSPoint(x: root.bounds.midX, y: root.bounds.midY)))
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        try handle.mouseDown(with: mouse(.leftMouseDown, edge))
        try handle.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: edge.x + 56, y: edge.y - 42)))
        XCTAssertEqual(card.bounds.size, NSSize(width: 506, height: 332))
        try handle.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: edge.x - 260, y: edge.y + 250)))
        try handle.mouseUp(with: mouse(.leftMouseUp, edge))
        XCTAssertEqual(saved, NSSize(width: 360, height: 216))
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
        tree.selectRowIndexes([0], byExtendingSelection: false)
        try press("\u{F700}", 126)
        XCTAssertNil(sidebar.selection)
        XCTAssertEqual(tree.selectedRow, -1)
    }
}
