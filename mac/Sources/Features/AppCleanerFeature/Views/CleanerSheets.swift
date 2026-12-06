import AppKit
import FrogKit
import SwiftUI

/// Lists every item before anything moves and says what Finder, macOS and the password prompt will ask.
/// Moving to the Trash is never the default action, so Return alone cannot confirm it.
struct CleanerConfirmationSheet: View {
    let pending: PendingRemoval
    let cleaner: CleanerModel
    let icon: CleanerIcon

    private var roots: CleanerRoots { cleaner.dependencies.roots }

    /// In the review's order: the app, then sure, likely and possible matches and shared items.
    private var removals: [PlannedRemoval] {
        let order = CleanerGroupKind.allCases
        func rank(_ removal: PlannedRemoval) -> Int {
            CleanerGroupKind.of(removal.item, showPossible: true).flatMap { order.firstIndex(of: $0) } ?? order.count
        }
        return pending.plan.removals.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    private var removing: (done: Int, total: Int)? {
        if case .removing(let done, let total) = cleaner.phase { return (done, total) }
        return nil
    }

    var body: some View {
        let plan = pending.plan, prompt = pending.prompt
        VStack(alignment: .leading, spacing: FrogStyle.space16) {
            Text(prompt.title).font(FrogType.title).tracking(-0.4).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(removals, id: \.item.id) { removal in itemRow(removal) }
                }.padding(FrogStyle.listInset)
            }
            .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
            .frogCardSurface()
            if let denied = prompt.finderDenied {
                VStack(alignment: .leading, spacing: 8) {
                    CleanerIssue(message: denied)
                    Button(RemovalSummary.SettingsLink.automation.title) {
                        NSWorkspace.shared.open(RemovalSummary.SettingsLink.automation.url)
                    }
                }
            }
            // One paragraph rather than a stack of loose lines; the rows above mark what Finder moves.
            if !prompt.notes.isEmpty {
                Text(prompt.notes.joined(separator: " ")).font(FrogType.small).foregroundStyle(FrogStyle.muted)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            if !plan.refused.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Left out").font(FrogType.label).foregroundStyle(FrogStyle.muted)
                    ForEach(plan.refused, id: \.item.id) { refusal in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(roots.shownPath(refusal.item.url)).font(FrogType.small)
                                .lineLimit(1).truncationMode(.middle)
                            Text(refusal.reason).font(FrogType.caption).foregroundStyle(FrogStyle.muted)
                        }
                    }
                }
            }
            if let removing {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(removing.done), total: Double(max(removing.total, 1)))
                    Text("Moving \(min(removing.done + 1, removing.total)) of \(removing.total)…")
                        .font(FrogType.small.monospacedDigit()).foregroundStyle(FrogStyle.muted)
                }
            } else {
                // The confirming action removes, so it is destructive rather than the primary.
                HStack(spacing: FrogStyle.space8) {
                    Spacer()
                    Button(prompt.cancel) { cleaner.cancelRemoval() }.keyboardShortcut(.cancelAction)
                    Button(prompt.confirm, role: .destructive) { Task { await cleaner.confirmRemoval() } }
                        .buttonStyle(.frog(.destructive))
                }
            }
        }
        .padding(FrogStyle.sheetPadding).frame(width: 480)
        .background(FrogStyle.canvas)
        .buttonStyle(.frog())
        .foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent)
        .interactiveDismissDisabled(removing != nil)
        // The sheet stays open for the whole removal, so the force-quit question is asked from here.
        .confirmationDialog(cleaner.forceQuit?.title ?? "", isPresented: Binding(get: { cleaner.forceQuit != nil }, set: {
            if !$0, cleaner.forceQuit != nil { cleaner.answerForceQuit(false) }
        }), titleVisibility: .visible) {
            Button("Force Quit", role: .destructive) { cleaner.answerForceQuit(true) }
            Button("Cancel", role: .cancel) { cleaner.answerForceQuit(false) }
        } message: {
            Text(cleaner.forceQuit?.message ?? "")
        }
    }

    private func itemRow(_ removal: PlannedRemoval) -> some View {
        let item = removal.item
        let parts = roots.shownParts(item.url)
        return HStack(spacing: FrogStyle.space8) {
            Group {
                if item.kind == .application, let app = pending.request.app {
                    CleanerAppIcon(identity: app, size: 20, icon: icon)
                } else {
                    Image(systemName: item.kind.symbol).font(.system(size: 12)).foregroundStyle(FrogStyle.muted)
                }
            }.frame(width: 20, height: 20).accessibilityHidden(true)
            HStack(spacing: FrogStyle.space6) {
                Text(parts.name).font(FrogType.body).lineLimit(1).layoutPriority(1)
                Text(parts.folder).font(FrogType.small).foregroundStyle(FrogStyle.muted).lineLimit(1).truncationMode(.middle)
            }.help(roots.shownPath(item.url))
            if item.owner == .administrator { FrogStatusLabel("Needs password", tone: .warning) }
            else if removal.route == .finder {
                FrogStatusLabel("Moved by Finder", tone: .off).help("Finder moves this item to the Trash, so it can ask for permission")
            }
            Spacer(minLength: 8)
            Text(size(of: item)).font(FrogType.body.monospacedDigit()).foregroundStyle(FrogStyle.muted)
        }.padding(.horizontal, FrogStyle.rowPadding).frame(minHeight: 30)
    }

    private func size(of item: CleanerItem) -> String {
        guard let bytes = pending.request.sizes[item.id]?.bytes ?? item.size else { return "—" }
        return CleanerFormat.bytes(bytes)
    }
}

/// "Recently moved": what Frog moved to the Trash in the last 30 days, with Put Back per removal.
struct CleanerRestoreView: View {
    let cleaner: CleanerModel
    @State private var expanded: Set<UUID> = []

    private var roots: CleanerRoots { cleaner.dependencies.roots }
    private static let relativeDate: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Recently moved").font(FrogType.section)
                Text("Items Frog moved to the Trash in the last 30 days.").font(FrogType.body).foregroundStyle(FrogStyle.muted)
            }
            if let issue = cleaner.issue { CleanerIssue(message: issue) }
            if let summary = cleaner.putBackSummary {
                CleanerPutBackSummaryView(summary: summary, roots: roots)
            } else if cleaner.records.isEmpty {
                FrogEmptyState(symbol: "tray", title: "Nothing moved yet",
                               message: "Items you move to the Trash with Frog appear here for 30 days.", tint: .red)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(cleaner.recentRows) { row in recordRow(row) }
                    }.padding(6)
                }
                .frame(maxHeight: 330).fixedSize(horizontal: false, vertical: true)
                .frogCardSurface()
            }
            Text("Items stay in the Trash until you empty it. After that, Frog cannot put them back.")
                .font(FrogType.small).foregroundStyle(FrogStyle.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                // After a Put Back, Done returns to the list; otherwise it closes the sheet.
                Button("Done") {
                    if cleaner.putBackSummary != nil { cleaner.dismissPutBack() } else { cleaner.showsRecent = false }
                }
                .buttonStyle(.frog(.primary)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(FrogStyle.sheetPadding).frame(width: 520).frame(maxHeight: 520)
        .background(FrogStyle.canvas)
        .buttonStyle(.frog())
        .foregroundStyle(FrogStyle.ink).tint(FrogStyle.accent)
    }

    private func recordRow(_ row: RecentlyMovedRow) -> some View {
        let record = row.record, open = expanded.contains(record.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    if open { expanded.remove(record.id) } else { expanded.insert(record.id) }
                } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(FrogStyle.muted).frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel(open ? "Hide items" : "Show items")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(record.title).font(FrogType.bodyMedium).lineLimit(1)
                        Text(Self.relativeDate.localizedString(for: record.date, relativeTo: Date()))
                            .font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
                    }
                    Text([row.detail, row.restoredText, row.missingText].compactMap { $0 }.joined(separator: " · "))
                        .font(FrogType.small.monospacedDigit()).foregroundStyle(FrogStyle.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                if cleaner.puttingBack == record.id { FrogSpinner() }
                if row.needsFinder { Button("Put Back in Finder") { openTrash() } }
                Button("Put Back") { Task { await cleaner.putBack(record.id) } }
                    .disabled(!row.canPutBack || cleaner.puttingBack != nil)
                IconAction("Remove from this list", symbol: "xmark") { Task { await cleaner.forget(record.id) } }
                    .disabled(cleaner.puttingBack == record.id)
                    .help("Forgets the record. The items stay where they are.")
            }
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(record.entries, id: \.original) { entry in
                        HStack(spacing: 8) {
                            Text(roots.shownPath(URL(fileURLWithPath: entry.original))).font(FrogType.small)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer(minLength: 8)
                            Text(RecentlyMovedRow.state(of: entry, missing: row.missing.contains(entry.original)))
                                .font(FrogType.caption).foregroundStyle(FrogStyle.muted).lineLimit(1)
                        }
                    }
                }.padding(.leading, 26)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8).frogHoverRow()
    }

    /// Finder's Put Back handles administrator items and items Frog has no Trash location for.
    private func openTrash() {
        let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? roots.home.appendingPathComponent(".Trash", isDirectory: true)
        NSWorkspace.shared.open(trash)
    }
}

/// What a Put Back did: how many items are back and why the others are not.
struct CleanerPutBackSummaryView: View {
    let summary: PutBackSummary
    let roots: CleanerRoots

    var body: some View {
        FrogCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: summary.restored == 0 ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(summary.restored == 0 ? FrogStyle.warning : FrogStyle.good).accessibilityHidden(true)
                    Text(summary.title).font(FrogType.section)
                }
                if !summary.failures.isEmpty {
                    // A removal of many items can fail as a whole after the Trash was emptied; the list scrolls then.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(summary.failures.enumerated()), id: \.offset) { _, failure in
                                CleanerPathRow(path: roots.shownPath(URL(fileURLWithPath: failure.path)), caption: failure.message)
                            }
                        }
                    }
                    .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
