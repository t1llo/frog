public import Foundation
import CoreServices

/// File events in some folders.
public protocol FileEventSource: Sendable {
    /// Calls `onChange` (on a background queue) with the paths of files created, renamed, written or given new
    /// extended attributes in `folders` or below. Paths are resolved, as FSEvents reports them.
    func watch(_ folders: [URL], onChange: @escaping @Sendable ([String]) -> Void) -> any CaptureSubscription
}

/// FSEvents on a background queue: the kernel tells Frog about changes, nothing polls.
public struct FSEventSource: FileEventSource {
    public init() {}

    public func watch(_ folders: [URL], onChange: @escaping @Sendable ([String]) -> Void) -> any CaptureSubscription {
        FSEventWatch(paths: Array(Set(folders.map(\.path))).sorted(), onChange: onChange)
    }
}

final class FSEventWatch: CaptureSubscription, @unchecked Sendable {
    private final class Box: @unchecked Sendable {
        let onChange: @Sendable ([String]) -> Void
        init(_ onChange: @escaping @Sendable ([String]) -> Void) { self.onChange = onChange }
    }

    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "frog.capture.events", qos: .userInitiated)

    init(paths: [String], onChange: @escaping @Sendable ([String]) -> Void) {
        let box = Unmanaged.passRetained(Box(onChange))
        var context = FSEventStreamContext(version: 0, info: box.toOpaque(), retain: nil,
                                           release: { info in
                                               guard let info else { return }
                                               Unmanaged<Box>.fromOpaque(info).release()
                                           }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let wanted = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemXattrMod)
            var changed: [String] = []
            for index in 0..<min(count, list.count) {
                let flag = flags[index]
                if flag & wanted != 0, flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0 {
                    changed.append(list[index])
                }
            }
            guard !changed.isEmpty else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().onChange(changed)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags) else {
            box.release()
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func cancel() {
        guard let stream = lock.withLock({ () -> FSEventStreamRef? in defer { self.stream = nil }; return self.stream }) else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit { cancel() }
}
