import AppKit
import FrogKit
import SwiftUI
import UniformTypeIdentifiers

/// An app's icon, from the Apps service's cache.
typealias CleanerIcon = @MainActor (AppIdentity, CGFloat) -> NSImage

/// The App cleaner's page. Nothing is read until it opens, and nothing is scanned until an app is picked or dropped.
struct CleanerPage: View {
    @Bindable var cleaner: CleanerModel
    let icon: CleanerIcon
    /// Saves the possible-matches setting.
    let setPossibleMatches: (Bool) -> Void
    @State private var dropTargeted = false
    /// Read from the cleaner's store when the page opens; hidden until then.
    @State private var noticeDismissed = true

    nonisolated static let fullDiskAccessNoticeFlag = "fullDiskAccessNoticeDismissed"

    var body: some View {
        FrogPage {
            FrogPageHeader(stepTitle ?? "App cleaner", subtitle: subtitle) {
                if showsBack {
                    Button("App cleaner", systemImage: "chevron.left") { cleaner.closeReview() }
                        .help("Back to the app list")
                        .frogDisabled(cleaner.isRemoving ? "Frog is still working" : nil)
                }
                Button("Recently moved", systemImage: "clock.arrow.circlepath") {
                    cleaner.dismissPutBack()
                    cleaner.showsRecent = true
                    Task { await cleaner.loadRecords() }
                }
            }
            // An open review says itself which of its items need Full Disk Access.
            if cleaner.fullDiskAccess == false, !noticeDismissed, cleaner.review == nil { fullDiskAccessNotice }
            if let issue = cleaner.issue { CleanerIssue(message: issue) }
            content
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if cleaner.outcome == nil, let review = cleaner.review {
                CleanerReviewFooter(cleaner: cleaner, review: review)
            }
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: FrogStyle.cardRadius).strokeBorder(FrogStyle.accent, lineWidth: 2)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in drop(providers) }
        .onExitCommand { if showsBack, !cleaner.isRemoving { cleaner.closeReview() } }
        .sheet(item: Binding(get: { cleaner.pending }, set: { if $0 == nil { cleaner.cancelRemoval() } })) { pending in
            CleanerConfirmationSheet(pending: pending, cleaner: cleaner, icon: icon)
        }
        .sheet(isPresented: $cleaner.showsRecent, onDismiss: { cleaner.dismissPutBack() }) {
            CleanerRestoreView(cleaner: cleaner)
        }
        .task {
            let store = cleaner.dependencies.store
            noticeDismissed = await Task.detached { store.flag(Self.fullDiskAccessNoticeFlag) }.value
            await cleaner.refreshFullDiskAccess()
        }
        .task {
            await cleaner.loadApps()
            await cleaner.measureAppSizes()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await cleaner.refreshFullDiskAccess()
                await cleaner.refreshRunning()
            }
        }
    }

    private var showsBack: Bool {
        cleaner.outcome == nil && (cleaner.review != nil || cleaner.phase == .scanning)
    }

    /// The app under review or being scanned names the toolbar's title.
    private var stepTitle: String? {
        guard cleaner.outcome == nil else { return nil }
        return cleaner.review?.app.name ?? (cleaner.phase == .scanning ? cleaner.scanningApp?.name : nil)
    }

    /// What the list asks for, or which app is under review: its version and bundle ID.
    private var subtitle: String? {
        if cleaner.outcome != nil { return nil }
        guard let review = cleaner.review else { return "Remove an app and the files it leaves behind" }
        let app = review.app
        return ([app.version, app.bundleID, review.removedApp ? "In the Trash" : nil] as [String?])
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The outcome, the review, or the app list.
    @ViewBuilder private var content: some View {
        if let outcome = cleaner.outcome {
            CleanerOutcomeView(outcome: outcome, cleaner: cleaner)
        } else if let review = cleaner.review {
            CleanerReviewView(cleaner: cleaner, review: review, icon: icon, setPossibleMatches: setPossibleMatches)
        } else if cleaner.phase == .scanning {
            FrogLoadingNote(cleaner.scanningApp.map { "Looking for \($0.name)'s files…" } ?? "Looking for the app's files…")
                .frame(maxWidth: .infinity).padding(.vertical, 36).frogCardSurface()
        } else {
            CleanerAppsView(cleaner: cleaner, icon: icon)
        }
    }

    private var fullDiskAccessNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").foregroundStyle(FrogStyle.muted).accessibilityHidden(true)
            Text("Full Disk Access lets Frog find and move all app data.")
                .font(FrogType.body).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Settings") { NSWorkspace.shared.open(RemovalSummary.SettingsLink.fullDiskAccess.url) }
            Button("Not now") {
                noticeDismissed = true
                let store = cleaner.dependencies.store
                Task.detached { try? store.setFlag(Self.fullDiskAccessNoticeFlag, true) }
            }
        }.padding(.horizontal, FrogStyle.rowInset)
    }

    /// The first file URL goes to the cleaner, which says when it is not an app.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !cleaner.isRemoving,
              let provider = providers.first(where: { $0.canLoadObject(ofClass: NSURL.self) }) else { return false }
        Task {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSURL.self) { value, _ in continuation.resume(returning: value as? URL) }
            }
            guard let url, url.isFileURL else { return }
            cleaner.dismissOutcome()
            await cleaner.open(url)
        }
        return true
    }
}

/// A problem in one sentence, under the page's header.
struct CleanerIssue: View {
    let message: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FrogStyle.space8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(FrogStyle.warning).accessibilityHidden(true)
            Text(message).font(FrogType.body).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, FrogStyle.rowInset)
        .accessibilityElement(children: .combine)
    }
}

/// An app's icon at a size, or the system's generic app icon for a bundle without one.
struct CleanerAppIcon: View {
    let identity: AppIdentity
    let size: CGFloat
    let icon: CleanerIcon

    var body: some View {
        Image(nsImage: icon(identity, size)).resizable().interpolation(.high)
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A path and a sentence about it, in a list of failures.
struct CleanerPathRow<Accessory: View>: View {
    let path: String
    let caption: String
    let accessory: Accessory

    init(path: String, caption: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.path = path; self.caption = caption; self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: FrogStyle.space12) {
            VStack(alignment: .leading, spacing: FrogStyle.space2) {
                Text(path).font(FrogType.body).lineLimit(1).truncationMode(.middle).help(path)
                Text(caption).font(FrogType.small).foregroundStyle(FrogStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: FrogStyle.space8)
            accessory
        }
    }
}
