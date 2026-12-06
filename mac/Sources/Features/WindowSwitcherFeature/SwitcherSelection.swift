/// The rows of an open list and which one is selected. The order is frozen while the list is open, so the row a
/// key moves to never jumps.
struct SwitcherSelection<ID: Hashable>: Equatable {
    private(set) var ids: [ID] = []
    private(set) var selected: ID?

    /// Opens on `ids` with the selection one step from `current` (the window in front): the next row, or the last
    /// one when `backwards`. Without a current window it is the first row (the last one backwards).
    mutating func begin(_ ids: [ID], current: ID?, backwards: Bool) {
        var seen = Set<ID>()
        self.ids = ids.filter { seen.insert($0).inserted }
        selected = current.flatMap { self.ids.contains($0) ? $0 : nil }
        step(backwards: backwards)
    }

    /// One row on, wrapping around.
    mutating func step(backwards: Bool) {
        guard !ids.isEmpty else { selected = nil; return }
        if let selected, let index = ids.firstIndex(of: selected) {
            self.selected = ids[(index + (backwards ? ids.count - 1 : 1)) % ids.count]
        } else {
            selected = backwards ? ids.last : ids.first
        }
    }

    /// Narrows the list to the rows matching the search and selects the best match. With the text deleted the
    /// list is the one opened, selected as on opening: after `current`, before it when it opened backwards.
    mutating func search(_ ids: [ID], query: String, current: ID?, backwards: Bool) {
        let empty = query.allSatisfy(\.isWhitespace)
        begin(ids, current: empty ? current : nil, backwards: empty && backwards)
    }

    mutating func select(_ id: ID) {
        if ids.contains(id) { selected = id }
    }

    /// Follows a new reading of the list: rows that closed leave, new rows join at the end, and the selection
    /// stays on its row, or, when that row closed, moves to the row that took its place.
    mutating func reconcile(_ available: [ID]) {
        let live = Set(available)
        let previous = Set(ids)
        // How many rows before the selected one stay: the row after them takes its place if it closed.
        let before = selected.flatMap { ids.firstIndex(of: $0) }.map { index in ids[..<index].count { live.contains($0) } }
        var seen = Set<ID>()
        ids = (ids.filter { live.contains($0) } + available.filter { !previous.contains($0) }).filter { seen.insert($0).inserted }
        guard let current = selected else { selected = ids.first; return }
        guard !live.contains(current) else { return }
        guard !ids.isEmpty else { selected = nil; return }
        selected = ids[min(before ?? 0, ids.count - 1)]
    }

    mutating func reset() { ids = []; selected = nil }
}
