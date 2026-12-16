import Foundation

/// What a modified click does to a grid selection, as rules rather than as
/// behaviour buried in a view. `NSCollectionView` supplies the plain and ⌘
/// clicks; it has no notion of a ⇧-run at all — unlike `NSTableView`, it treats
/// every modified click as a toggle — so that part is ours, and being ours it is
/// worth stating somewhere it can be tested.
public enum GridSelection {
    /// Resolve the keyboard target by identity after a reload, sort or page change.
    /// Off-page selections still participate in batch operations.
    public static func currentIndex(in ids: [String], selection: Set<String>, preferred: String?) -> Int? {
        if let preferred, selection.contains(preferred), let index = ids.firstIndex(of:preferred) { return index }
        return ids.firstIndex { selection.contains($0) }
    }

    /// Modified clicks retain other pages; a plain click replaces the full selection.
    public static func mergingPages(_ current: Set<String>, visibleIDs: Set<String>, visibleSelection: Set<String>, extend: Bool) -> Set<String> {
        let visible = visibleSelection.intersection(visibleIDs)
        return extend ? current.subtracting(visibleIDs).union(visible) : visible
    }
    /// A ⇧-click selects the whole run between the anchor and the clicked item,
    /// and keeps whatever was already picked out one by one. Finder's rule: after
    /// clicking 1 and ⌘-clicking 3, ⇧-clicking 5 leaves 1, 3, 4 and 5 selected —
    /// the run does not throw away the 1.
    public static func extending(_ current: Set<Int>,from anchor: Int,to index: Int) -> Set<Int> {
        current.union(min(anchor,index)...max(anchor,index))
    }
    /// Where the next ⇧-run will start. A plain or ⌘ click moves the anchor to
    /// itself; a ⇧-click leaves it, so a run can be stretched and restretched from
    /// the same place. With no anchor yet, the clicked item becomes one, which is
    /// what makes the first ⇧-click in a fresh grid do something sensible instead
    /// of nothing.
    public static func anchor(after index: Int,extend: Bool,previous: Int?) -> Int {
        extend ? (previous ?? index) : index
    }
}
