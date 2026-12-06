public import Foundation

/// Something being watched; `cancel()` stops it for good.
public protocol CaptureSubscription: Sendable {
    func cancel()
}

/// Where macOS saves screenshots, and word when that changes.
public protocol CaptureLocationSource: Sendable {
    /// Reads the system's screenshot preferences now. Not on the main actor: it may ask `cfprefsd`.
    func current() -> CaptureLocation
    /// Calls `onChange` (on any thread) whenever the preferences may have changed. Spurious calls are fine.
    func watch(_ onChange: @escaping @Sendable () -> Void) -> any CaptureSubscription
}

/// The live source: `com.apple.screencapture` read through CFPreferences, its plist watched with a vnode source,
/// so a new save folder is followed at once and nothing runs while nothing changes.
public struct SystemCaptureLocation: CaptureLocationSource {
    static let domain = "com.apple.screencapture"
    let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public func current() -> CaptureLocation {
        let domain = Self.domain as CFString
        CFPreferencesAppSynchronize(domain)
        func string(_ key: String) -> String? {
            CFPreferencesCopyAppValue(key as CFString, domain) as? String
        }
        let folder = Self.folder(location: string("location"), home: home)
        let legacyTarget = string("target")
        return CaptureLocation(folder: folder,
                               screenshotTarget: string("target-screenshot") ?? legacyTarget ?? "file",
                               recordingTarget: string("target-screenrecording") ?? legacyTarget ?? "file",
                               namePrefix: string("name"))
    }

    /// The save folder for a `location` preference: the folder when it exists, the Desktop otherwise. Resolved, as
    /// FSEvents reports paths.
    static func folder(location: String?, home: URL) -> URL {
        if let location, !location.isEmpty {
            let expanded = location.hasPrefix("~")
                ? home.path + location.dropFirst()
                : location
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
                return url.realPath
            }
        }
        return home.appendingPathComponent("Desktop", isDirectory: true).realPath
    }

    public func watch(_ onChange: @escaping @Sendable () -> Void) -> any CaptureSubscription {
        let preferences = home.appendingPathComponent("Library/Preferences", isDirectory: true)
        return FileWatch(file: preferences.appendingPathComponent("\(Self.domain).plist"), onChange: onChange)
    }
}

/// Watches one file that is replaced atomically (as `cfprefsd` writes plists): a vnode source on the file, opened
/// again after each replacement, and on its folder while the file does not exist.
final class FileWatch: CaptureSubscription, @unchecked Sendable {
    private let file: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "frog.capture.location", qos: .utility)
    // Touched only on `queue`.
    private var source: (any DispatchSourceFileSystemObject)?
    private var cancelled = false

    init(file: URL, onChange: @escaping @Sendable () -> Void) {
        self.file = file
        self.onChange = onChange
        queue.async { [weak self] in self?.arm() }
    }

    func cancel() {
        queue.async {
            self.cancelled = true
            self.source?.cancel()
            self.source = nil
        }
    }

    deinit {
        cancelled = true
        source?.cancel()
        source = nil
    }

    private func arm() {
        guard !cancelled else { return }
        source?.cancel()
        source = nil
        var target = file
        var descriptor = open(file.path, O_EVTONLY)
        let watchingFolder = descriptor < 0
        if watchingFolder {
            target = file.deletingLastPathComponent()
            descriptor = open(target.path, O_EVTONLY)
            guard descriptor >= 0 else { return }
        }
        let events: DispatchSource.FileSystemEvent = watchingFolder ? [.write] : [.write, .extend, .attrib, .delete, .rename]
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source, !self.cancelled else { return }
            let data = source.data
            if watchingFolder {
                // Wait for the file to appear; other files in the folder change all the time.
                guard FileManager.default.fileExists(atPath: self.file.path) else { return }
                self.arm()
            } else if !data.isDisjoint(with: [.delete, .rename]) {
                self.arm()
            }
            self.onChange()
        }
        source.setCancelHandler { close(descriptor) }
        self.source = source
        source.resume()
    }
}
