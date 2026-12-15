import Foundation

/// Window history holds paths and tab identities, never editors or their buffers.
final class NavigationHistory {
    struct Place: Equatable {
        let url: URL?
        let documentID: UUID
        let pos: Pos

        fileprivate func isNear(_ other: Place) -> Bool {
            let sameDocument = url.map { $0 == other.url } ?? (documentID == other.documentID)
            return sameDocument && pos.line == other.pos.line
        }
    }

    enum Visit { case opened, missing, cancelled }

    private static let capacity = 100
    private var previous = [Place]()
    private var next = [Place]()
    private var travelling = false

    func note(_ place: Place) {
        guard !travelling else { return }
        if let last = previous.last, last.isNear(place) {
            previous[previous.count - 1] = place
        } else {
            previous.append(place)
            if previous.count > Self.capacity { previous.removeFirst() }
        }
        next.removeAll()
    }

    /// Opening a file can cause the tab controller to record another jump.
    /// Ignore those callbacks until the visit succeeds or is cancelled.
    func travel(back: Bool, from current: Place, visit: (Place) -> Visit) {
        guard !travelling else { return }
        travelling = true
        defer { travelling = false }
        while let place = back ? previous.popLast() : next.popLast() {
            if place.isNear(current) && place.pos == current.pos { continue }
            switch visit(place) {
            case .missing:
                continue
            case .cancelled:
                if back { previous.append(place) } else { next.append(place) }
            case .opened:
                if back { next.append(current) } else { previous.append(current) }
            }
            return
        }
    }
}
