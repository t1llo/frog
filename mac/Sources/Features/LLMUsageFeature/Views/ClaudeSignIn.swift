// Starts Claude Code's own sign-in in Terminal. Frog only opens it; the login stays Claude Code's, in its Keychain item.
import AppKit
import Foundation

@MainActor
enum ClaudeSignIn {
    /// The one account Frog reads: nothing opens when its login is current or Claude Code could renew it.
    static func start(_ model: LLMUsageModel) {
        Task { @MainActor in
            guard await model.beginClaudeSignIn() else { return }
            open(command: model.claudeSignInCommand)
        }
    }

    /// The same for one account while each is shown, in that account's own Claude Code folder.
    static func start(_ model: LLMUsageModel, account: String) {
        Task { @MainActor in
            guard await model.beginClaudeSignIn(for: account) else { return }
            open(command: model.claudeSignInCommand(for: account))
        }
    }

    /// "Sign in to Claude Code for B…", or while its login is checked first, "Checking B’s login…".
    static func accountSignInTitle(_ account: UsageAccountSummary) -> String {
        account.checkingSignIn ? "Checking \(account.label)’s login…" : "Sign in to Claude Code for \(account.label)…"
    }

    /// Signs Claude Code in to a new profile for an account known only from the Claude app, after the view explained it.
    static func startLiveSetup(_ model: LLMUsageModel, account: String) {
        open(command: model.liveSetupCommand(for: account))
    }

    static func liveSetupTitle(_ label: String) -> String { "Set up live readings for \(label)?" }
    static func liveSetupMessage(_ label: String) -> String {
        "Opens Terminal to sign in to Claude Code as \(label). Make sure your browser is signed in to \(label)’s Claude account. "
            + "Frog then checks \(label)’s limits with Anthropic every minute; when that login runs out, Claude Code renews it "
            + "with one tiny request on \(label)’s plan."
    }

    /// Explains live readings, then opens Terminal on request. For the popup, which has closed by then.
    static func confirmLiveSetup(_ model: LLMUsageModel, account: UsageAccountSummary) {
        let alert = NSAlert()
        alert.messageText = liveSetupTitle(account.label)
        alert.informativeText = liveSetupMessage(account.label)
        alert.addButton(withTitle: "Open Terminal")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        startLiveSetup(model, account: account.id)
    }

    static func open(command: String?) {
        guard let command, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            openClaudeCodePage()
            return
        }
        Task {
            // The launcher is a small file; it is written off the main actor all the same.
            let file = try? await Task.detached(priority: .userInitiated) { try Self.launcher(command: command) }.value
            guard let file else { openClaudeCodePage(); return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: configuration)
        }
    }

    /// No Claude Code on this Mac yet; its page says how to get it.
    private static func openClaudeCodePage() {
        if let page = URL(string: "https://claude.com/claude-code") { NSWorkspace.shared.open(page) }
    }

    /// A session-only Terminal profile: it runs the one command and closes its window when that succeeds, leaving the
    /// user's own profiles alone.
    nonisolated static func launcher(command: String, directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = directory.appendingPathComponent("Frog-claude-sign-in", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let profile: [String: Any] = ["name": "Sign in to Claude Code", "type": "Window Settings",
                                      "CommandString": command, "RunCommandAsShell": false, "shellExitAction": 1,
                                      "rowCount": 24, "columnCount": 100]
        let file = folder.appendingPathComponent("Sign in to Claude Code.terminal")
        try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0).write(to: file, options: .atomic)
        return file
    }
}
