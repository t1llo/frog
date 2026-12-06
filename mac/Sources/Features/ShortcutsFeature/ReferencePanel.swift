import AppKit
import FrogCore
import FrogKit
import Observation
import SwiftUI

/// Loads and caches app icons off the main actor so SwiftUI rows never block on disk I/O.
@MainActor
@Observable
final class ShortcutIconCache {
    private enum Entry { case missing, image(NSImage) }

    private var entries: [String: Entry] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let load: @Sendable (String) -> NSImage?

    init(load: @escaping @Sendable (String) -> NSImage? = ShortcutIconCache.loadIcon) {
        self.load = load
    }

    func image(for path: String) -> NSImage? {
        if case .image(let image) = entries[path] { return image }
        return nil
    }

    func request(_ path: String) {
        guard entries[path] == nil, tasks[path] == nil else { return }
        let load = load
        tasks[path] = Task { [weak self] in
            let image = await Task.detached(priority: .utility) { load(path) }.value
            guard let self, !Task.isCancelled else { return }
            self.tasks[path] = nil
            self.entries[path] = image.map(Entry.image) ?? .missing
        }
    }

    func clear() {
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        entries = [:]
    }

    nonisolated static func loadIcon(at path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let icon = NSWorkspace.shared.icon(forFile: resolved)
        icon.size = NSSize(width: 20, height: 20)
        return icon
    }
}

/// What the reference panel shows. Filled just before the panel is ordered front; the panel itself is built once.
@MainActor
@Observable
final class ReferenceModel {
    var groups: [ReferenceGroup] = []
    let icons: ShortcutIconCache

    init(icons: ShortcutIconCache = ShortcutIconCache()) {
        self.icons = icons
    }
}

/// Shows and hides the shortcut reference. Live it is a `PrebuiltPanel`; tests count the calls.
@MainActor
protocol ReferencePresenting: AnyObject {
    var isShown: Bool { get }
    func show(height: CGFloat)
    func hide()
    func tearDown()
}

/// The shortcut reference, built once when Shortcuts starts (rule 4) and only filled and ordered front when its
/// key goes down. It never takes the keyboard, so the front app keeps its focus.
@MainActor
final class ReferencePanel: ReferencePresenting {
    private let panel: PrebuiltPanel<ReferenceView>

    init(model: ReferenceModel) {
        panel = PrebuiltPanel(size: CGSize(width: ReferenceLayout.width, height: 360), placement: .center,
                              allowsKey: false, perfName: "shortcut to shortcut reference") {
            ReferenceView(model: model)
        }
        panel.hidesOnResignKey = false
    }

    var isShown: Bool { panel.isShown }

    func show(height: CGFloat) {
        panel.resize(to: CGSize(width: ReferenceLayout.width, height: height))
        panel.show()
    }

    func hide() { panel.hide() }

    func tearDown() {
        panel.hide()
        panel.panel.close()
        panel.panel.contentView = nil
    }

    /// The most the panel may be on the display it opens on: the visible height less a margin.
    static func maximumHeight() -> CGFloat {
        PanelPlacement.activeScreen().map { $0.visibleFrame.height - 80 } ?? 640
    }
}

struct ReferenceView: View {
    let model: ReferenceModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ReferenceLayout.titleGap) {
                Text("Frog shortcuts").font(FrogType.title).tracking(-0.4).accessibilityAddTraits(.isHeader)
                if model.groups.isEmpty {
                    // Shown while its key is held, so it can't offer a button: it says where shortcuts are set.
                    FrogEmptyState(symbol: "command", title: "No shortcuts yet",
                                   message: "Give an app or an action a key in Shortcuts, then hold this shortcut to see them here.",
                                   tint: .blue)
                        .frogCardSurface()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.groups.enumerated()), id: \.element.id) { index, group in
                            ReferenceCaption(title: group.title, first: index == 0)
                            ForEach(group.items) { item in
                                ReferenceRow(item: item, icons: model.icons)
                            }
                        }
                    }
                    .padding(.bottom, ReferenceLayout.cardBottom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frogCardSurface()
                }
            }
            .padding(ReferenceLayout.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .bottomScrollFade(height: 20)
        .foregroundStyle(FrogStyle.ink)
        .frogPanel()
        .environment(\.frogDenseContainer, true)
    }
}

/// A group's caption inside the card, on the rows' text edge.
private struct ReferenceCaption: View {
    let title: String
    let first: Bool

    var body: some View {
        SectionCaption(title)
            .padding(.horizontal, FrogStyle.cardPadding)
            .padding(.top, first ? 10 : FrogStyle.space16).padding(.bottom, FrogStyle.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One row: the app's icon or the action's symbol in the accent, the title, and the keys on the trailing edge.
private struct ReferenceRow: View {
    let item: ReferenceItem
    let icons: ShortcutIconCache

    var body: some View {
        HStack(spacing: FrogStyle.space10) {
            Group {
                if let path = item.appPath, let icon = icons.image(for: path) {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: item.symbol).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FrogStyle.accent)
                }
            }
            .frame(width: 22).accessibilityHidden(true)
            .task(id: item.appPath) {
                if let path = item.appPath { icons.request(path) }
            }
            Text(item.title).font(FrogType.row).lineLimit(1)
            Spacer(minLength: FrogStyle.space8)
            KeyCaps(item.combo)
        }
        .padding(.horizontal, FrogStyle.cardPadding)
        .frame(height: ReferenceLayout.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(KeyNames.text(item.combo))
    }
}
