import Foundation

/// Tells, on the main queue, when files under some folders change: the paths touched, a moment after
/// they were (FSEvents batches what happens within the latency).
final class Watcher {
    private var stream: FSEventStreamRef?
    private let onChange: ([String]) -> Void

    init(_ folders: [String], onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        stream = FSEventStreamCreate(nil, { _, info, _, paths, _, _ in
            let watcher = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue()
            watcher.onChange(Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? [])
        }, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, UInt32(flags))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
