import AppKit
import Darwin
import FrogKit

/// Mac commands: the screen, sleep and power, the Finder folders, the current app. Ids (`system:<raw value>`) are the
/// old app's, so learned choices carry over.
enum SystemCommand: String, CaseIterable, Sendable {
    case lockScreen, sleep, sleepDisplays, screenSaver, logOut, restart, shutDown
    case openHome, openDesktop, openDocuments, openDownloads, openApplications, openUtilities, openLibrary
    case screenshot, hideApplication

    var title: String {
        switch self {
        case .lockScreen: "Lock screen"
        case .sleep: "Sleep"
        case .sleepDisplays: "Sleep displays"
        case .screenSaver: "Start screen saver"
        case .logOut: "Log out"
        case .restart: "Restart"
        case .shutDown: "Shut down"
        case .openHome: "Open home folder"
        case .openDesktop: "Open Desktop folder"
        case .openDocuments: "Open Documents folder"
        case .openDownloads: "Open Downloads folder"
        case .openApplications: "Open Applications folder"
        case .openUtilities: "Open Utilities folder"
        case .openLibrary: "Open Library folder"
        case .screenshot: "Screenshot controls"
        case .hideApplication: "Hide current app"
        }
    }

    /// Where it takes effect, beside its title.
    var scope: String {
        switch self {
        case .openHome, .openDesktop, .openDocuments, .openDownloads, .openApplications, .openUtilities, .openLibrary: "Finder"
        case .hideApplication: "Current app"
        default: "Mac"
        }
    }

    var keywords: String {
        switch self {
        case .lockScreen: "lock computer away password"
        case .sleep: "suspend standby power"
        case .sleepDisplays: "screen display monitor off dark"
        case .screenSaver: "screensaver idle"
        case .logOut: "logout sign out signout user session"
        case .restart: "reboot reset power"
        case .shutDown: "shutdown power off turn off halt"
        case .screenshot: "capture screen record"
        case .hideApplication: "hide window"
        default: "folder finder"
        }
    }

    var symbol: String {
        switch self {
        case .lockScreen: "lock.fill"
        case .sleep: "moon.zzz"
        case .sleepDisplays: "display"
        case .screenSaver: "sparkles.tv"
        case .logOut: "rectangle.portrait.and.arrow.right"
        case .restart: "arrow.clockwise"
        case .shutDown: "power"
        case .openHome: "house"
        case .openDesktop: "desktopcomputer"
        case .openDocuments: "doc.text"
        case .openDownloads: "arrow.down.to.line"
        case .openApplications: "square.grid.2x2"
        case .openUtilities: "wrench.and.screwdriver"
        case .openLibrary: "folder"
        case .screenshot: "camera.viewfinder"
        case .hideApplication: "eye.slash"
        }
    }

    /// Commands that end the session or the Mac's power ask for a second Return.
    var confirmation: String? {
        switch self {
        case .logOut: "Press Return again to log out"
        case .restart: "Press Return again to restart"
        case .shutDown: "Press Return again to shut down"
        default: nil
        }
    }

    /// A folder or app the command opens, or nil for a command that acts.
    var destination: URL? {
        let files = FileManager.default
        switch self {
        case .openHome: return files.homeDirectoryForCurrentUser
        case .openDesktop: return files.urls(for: .desktopDirectory, in: .userDomainMask).first
        case .openDocuments: return files.urls(for: .documentDirectory, in: .userDomainMask).first
        case .openDownloads: return files.urls(for: .downloadsDirectory, in: .userDomainMask).first
        case .openApplications: return URL(fileURLWithPath: "/Applications", isDirectory: true)
        case .openUtilities: return URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true)
        case .openLibrary: return files.urls(for: .libraryDirectory, in: .userDomainMask).first
        case .screenshot: return URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app", isDirectory: true)
        case .screenSaver: return URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app", isDirectory: true)
        default: return nil
        }
    }

    var id: String { "system:\(rawValue)" }
}

enum SystemCommandError: Error, LocalizedError, CustomStringConvertible {
    case failed(String)
    var description: String {
        switch self { case .failed(let message): message }
    }
    var errorDescription: String? { description }
}

/// Runs system commands. A protocol, so tests check what the bar asks for without locking or restarting anything.
@MainActor
protocol SystemCommandPerforming: AnyObject {
    /// `frontApp` is the app that was in front when the bar opened.
    func perform(_ command: SystemCommand, frontApp: pid_t?) async throws
}

/// The real commands. Nothing here synthesises keys or needs Accessibility; slow calls run off the main actor.
@MainActor
final class LiveSystemCommands: SystemCommandPerforming {
    private let open: @MainActor (URL) async throws -> Void

    init(open: @escaping @MainActor (URL) async throws -> Void) {
        self.open = open
    }

    func perform(_ command: SystemCommand, frontApp: pid_t?) async throws {
        if let destination = command.destination {
            try await open(destination)
            return
        }
        switch command {
        case .hideApplication:
            guard let pid = frontApp, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
                throw SystemCommandError.failed("There is no app to hide.")
            }
            app.hide()
        case .lockScreen:
            try await Task.detached(priority: .userInitiated) { try Self.lockScreen() }.value
        case .sleep:
            try await Task.detached(priority: .userInitiated) { try Self.pmset("sleepnow") }.value
        case .sleepDisplays:
            try await Task.detached(priority: .userInitiated) { try Self.pmset("displaysleepnow") }.value
        case .logOut:
            try await Task.detached(priority: .userInitiated) { try Self.tellLoginWindow("rlgo") }.value
        case .restart:
            try await Task.detached(priority: .userInitiated) { try Self.tellLoginWindow("rest") }.value
        case .shutDown:
            try await Task.detached(priority: .userInitiated) { try Self.tellLoginWindow("shut") }.value
        default:
            throw SystemCommandError.failed("\(command.title) is not available.")
        }
    }

    /// The login framework's immediate lock, as the Lock Screen menu item uses; display sleep (which locks when a
    /// password is required) where it is missing.
    nonisolated private static func lockScreen() throws {
        typealias Lock = @convention(c) () -> Int32
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: Lock.self)()
            return
        }
        try pmset("displaysleepnow")
    }

    nonisolated private static func pmset(_ argument: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw SystemCommandError.failed("macOS could not be asked to sleep.") }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SystemCommandError.failed("macOS did not sleep (pmset \(process.terminationStatus)).") }
    }

    /// Restart, shut down and log out as the Apple menu asks for them: an Apple event to loginwindow, which asks
    /// every app to quit first, so an app with unsaved work can still stop it.
    nonisolated private static func tellLoginWindow(_ eventID: String) throws {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
        let event = NSAppleEventDescriptor(eventClass: fourCharCode("aevt"), eventID: fourCharCode(eventID),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        do {
            _ = try event.sendEvent(options: [.noReply], timeout: 10)
        } catch {
            throw SystemCommandError.failed("macOS refused the request. Allow Frog under Privacy & Security › Automation.")
        }
    }

    nonisolated static func fourCharCode(_ text: String) -> FourCharCode {
        text.utf8.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}
