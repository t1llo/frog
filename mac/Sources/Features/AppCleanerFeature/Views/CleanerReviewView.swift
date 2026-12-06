import AppKit
import FrogKit
import SwiftUI

/// One app's bundle and leftovers, grouped by how sure Frog is, with what moves ticked.
struct CleanerReviewView: View {
    let cleaner: CleanerModel
    let review: CleanerReview
    let icon: CleanerIcon
    let setPossibleMatches: (Bool) -> Void
    private var showPossible: Bool { cleaner.showPossibleMatches }
    private var roots: CleanerRoots { cleaner.dependencies.roots }

    var body: some View {
        VStack(alignment: .leading, spacing: FrogStyle.sectionSpacing - 8) {
            notices
            ForEach(review.groups(showPossible: showPossible)) { group in groupView(group) }
            if review.nothingElseFound(showPossible: showPossible) != nil {
                Text(review.removedApp ? "No files found." : "No other files found.").font(FrogType.body)
                    .foregroundStyle(FrogStyle.muted).padding(.horizontal, FrogStyle.rowInset)
            }
            possibleMatchesButton
        }
    }

    /// Possible matches are hidden unless asked for, and never ticked.
    @ViewBuilder private var possibleMatchesButton: some View {
        let possible = review.items.filter { $0.kind != .application && $0.confidence == .possible }.count
        if possible > 0 {
            Button(showPossible ? "Hide possible matches" : "Show \(possible) possible \(possible == 1 ? "match" : "matches")") {
                setPossibleMatches(!showPossible)
            }
        }
    }

    @ViewBuilder private var notices: some View {
        let app = review.app
        if cleaner.reviewedAppRunning && !review.removedApp {
            notice("\(app.name) is running. Frog quits it first.", symbol: "play.circle")
        }
        if let uninstaller = app.vendorUninstaller, !review.removedApp {
            notice("\(app.name) has its own uninstaller.", symbol: "shippingbox") {
                Button("Open Uninstaller") { NSWorkspace.shared.open(URL(fileURLWithPath: uninstaller)) }
            }
        }
        if app.hasSystemExtensions, !review.removedApp {
            notice("Finder removes its system extension with it.", symbol: "puzzlepiece.extension")
        }
        if let fullDiskAccess = review.fullDiskAccessNotice {
            notice(fullDiskAccess, symbol: "lock.shield") {
                Button("Open Settings") { NSWorkspace.shared.open(RemovalSummary.SettingsLink.fullDiskAccess.url) }
            }
        }
    }

    private func notice(_ text: String, symbol: String) -> some View {
        notice(text, symbol: symbol) { EmptyView() }
    }

    private func notice<Action: View>(_ text: String, symbol: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(FrogStyle.muted).frame(width: 18).accessibilityHidden(true)
            Text(text).font(FrogType.body).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }.padding(.horizontal, FrogStyle.rowInset)
    }

    private func groupView(_ group: CleanerGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FrogSectionHeader(group.kind.title, count: group.items.count)
            VStack(spacing: 2) {
                ForEach(group.items) { item in itemRow(item) }
            }.padding(6).frogCardSurface()
        }
    }

    private func itemRow(_ item: CleanerItem) -> some View {
        let path = roots.shownPath(item.url)
        let parts = roots.shownParts(item.url)
        return HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { review.selected.contains(item.id) }, set: { _ in cleaner.toggle(item.id) })) { EmptyView() }
                .toggleStyle(.frogCheckbox).accessibilityLabel(path)
            // The name and reason tick the item too, not only the checkbox.
            HStack(spacing: 10) {
                if item.kind == .application {
                    CleanerAppIcon(identity: review.app, size: 24, icon: icon)
                } else {
                    Image(systemName: item.kind.symbol).font(.system(size: 13)).foregroundStyle(FrogStyle.muted)
                        .frame(width: 24).accessibilityHidden(true)
                }
                // The item's name leads; its folder and why it matched follow, so a long path is cut in the folder.
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(parts.name).font(FrogType.body).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        if item.owner == .administrator { FrogStatusLabel("Needs password", tone: .warning) }
                        if review.needsFullDiskAccessToMove(item) { FrogStatusLabel("Needs Full Disk Access", tone: .warning) }
                        if !item.sharedWith.isEmpty {
                            FrogBadge("Also used by \(item.sharedWith.formatted(.list(type: .and)))")
                        }
                    }
                    HStack(spacing: 0) {
                        Text(parts.folder).lineLimit(1).truncationMode(.middle)
                        Text(" · " + item.reason).lineLimit(1).layoutPriority(1)
                    }.font(FrogType.small).foregroundStyle(FrogStyle.muted)
                }.help(path)
                Spacer(minLength: 8)
                size(of: item)
            }
            .contentShape(Rectangle()).onTapGesture { cleaner.toggle(item.id) }
            IconAction("Show in Finder", symbol: "arrow.up.forward") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6).frogHoverRow()
    }

    @ViewBuilder private func size(of item: CleanerItem) -> some View {
        if let bytes = review.sizes[item.id]?.bytes ?? item.size {
            let incomplete = review.sizes[item.id]?.complete == false
            Text((incomplete ? "≥ " : "") + CleanerFormat.bytes(bytes))
                .font(FrogType.small.monospacedDigit()).foregroundStyle(FrogStyle.muted)
        } else if review.sizes.isEmpty, review.measures(item) {
            // Sizes arrive together once the measuring finishes.
            FrogSkeleton(width: 40, height: 14).accessibilityLabel("Measuring")
        } else {
            Text("—").font(FrogType.small).foregroundStyle(FrogStyle.muted).accessibilityLabel("Size unknown")
                .help(review.measures(item) ? "Frog could not measure this item." : "Frog needs Full Disk Access to measure this item.")
        }
    }
}

/// Stays at the bottom of the page while a review is open.
struct CleanerReviewFooter: View {
    let cleaner: CleanerModel
    let review: CleanerReview

    var body: some View {
        let count = review.selectedCount
        let shown = review.groups(showPossible: cleaner.showPossibleMatches).flatMap(\.items)
        let allTicked = !shown.isEmpty && shown.allSatisfy { review.selected.contains($0.id) }
        HStack(spacing: 12) {
            Text(review.selectionSummary()).font(FrogType.body.monospacedDigit()).foregroundStyle(FrogStyle.muted)
            Button(allTicked ? "Deselect all" : "Select all") { cleaner.setAll(selected: !allTicked) }
            Spacer()
            // The page's one main action; the sheet it opens names what moves and holds the confirmation.
            Button("Move to Trash…", systemImage: "trash") { Task { await cleaner.prepareRemoval() } }
                .buttonStyle(.frog(.primary))
                .frogDisabled(count == 0 ? "Tick the files to move first"
                              : ![.reviewing, .idle].contains(cleaner.phase) ? "Frog is still working" : nil)
        }
        .padding(.horizontal, FrogStyle.rowInset).padding(.vertical, FrogStyle.space10)
        .frogCardSurface()
        .frame(maxWidth: FrogStyle.pageWidth, alignment: .leading)
        .padding(.horizontal, FrogStyle.pagePadding).padding(.vertical, FrogStyle.space10)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The canvas behind the card keeps the scrolled page from showing through around it.
        .background(FrogStyle.canvas)
    }
}

/// What a removal did: what moved, what did not and why, and how to free the space.
struct CleanerOutcomeView: View {
    let outcome: RemovalOutcome
    let cleaner: CleanerModel

    var body: some View {
        // After Put Back, its summary takes the outcome's place until Done.
        if let putBack = cleaner.putBackSummary {
            VStack(alignment: .leading, spacing: 12) {
                CleanerPutBackSummaryView(summary: putBack, roots: cleaner.dependencies.roots)
                HStack {
                    Spacer()
                    Button("Done") { cleaner.dismissPutBack(); cleaner.dismissOutcome() }
                        .buttonStyle(.frog(.primary)).keyboardShortcut(.defaultAction)
                }
            }
        } else {
            outcomeView
        }
    }

    private var outcomeView: some View {
        let summary = RemovalSummary(outcome)
        let roots = cleaner.dependencies.roots
        return FrogCard { VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: outcome.moved.isEmpty ? "exclamationmark.circle" : "checkmark.circle")
                    .foregroundStyle(outcome.moved.isEmpty ? FrogStyle.warning : FrogStyle.good).accessibilityHidden(true)
                Text(summary.title).font(FrogType.section)
            }
            if let failureTitle = summary.failureTitle {
                VStack(alignment: .leading, spacing: 8) {
                    Text(failureTitle).font(FrogType.label).foregroundStyle(FrogStyle.muted)
                    ForEach(Array(outcome.failures.enumerated()), id: \.offset) { _, failure in
                        CleanerPathRow(path: roots.shownPath(URL(fileURLWithPath: failure.path)), caption: failure.message) {
                            if let link = RemovalSummary.settingsLink(for: failure.message) {
                                Button(link.title) { NSWorkspace.shared.open(link.url) }
                            }
                        }
                    }
                }
            }
            if !summary.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(summary.notes, id: \.self) { note in
                        Text(note).font(FrogType.small).foregroundStyle(FrogStyle.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack {
                Spacer()
                if let record = outcome.record {
                    Button("Put Back") { Task { await cleaner.putBack(record.id) } }
                        .disabled(cleaner.puttingBack != nil)
                }
                Button("Done") { cleaner.dismissOutcome() }.buttonStyle(.frog(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        } }
    }
}
