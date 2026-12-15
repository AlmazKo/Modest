import Foundation

/// A single recent folder per worker. Only the worker's serial queue reads or writes the entry.
/// Expiry never captures the value, so switching folders releases the old index immediately.
final class ProjectCache<Value>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let lifetime: DispatchTimeInterval
    private var entry: (root: URL, value: Value, deadline: DispatchTime)?

    init(queue: DispatchQueue, lifetime: DispatchTimeInterval = .seconds(5)) {
        self.queue = queue
        self.lifetime = lifetime
    }

    func value(for root: URL, build: (URL) -> Value) -> Value {
        dispatchPrecondition(condition: .onQueue(queue))
        if let entry, entry.root == root, DispatchTime.now() < entry.deadline { return entry.value }
        entry = nil
        let value = build(root)
        let deadline = DispatchTime.now() + lifetime
        entry = (root, value, deadline)
        queue.asyncAfter(deadline: deadline) { [weak self] in
            if self?.entry?.deadline == deadline { self?.entry = nil }
        }
        return value
    }
}
