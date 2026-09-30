import Foundation

/// Turns scroll events over the gallery's stage into steps between photos. A wheel
/// notch is one event, so each one is a step. A trackpad or Magic Mouse sends
/// dozens of small deltas per swipe followed by momentum, so those add up to one
/// step per gesture: stepping on every threshold crossed let one flick skip a
/// whole row of photos, and momentum kept it going after the fingers had lifted.
///
/// Directions follow the content: scrolling that would move a page up or to the
/// left brings the next photo, the way the filmstrip itself would scroll.
public struct GalleryScroll: Sendable {
    public enum Phase: Sendable { case none, began, changed, ended, momentum }
    /// Points a precise gesture must travel before it counts as a step.
    public static let threshold: Double = 24
    private var travelled: Double = 0
    private var stepped = false
    public init() {}
    /// Returns -1 for the previous photo, 1 for the next, or 0.
    public mutating func step(deltaX: Double,deltaY: Double,precise: Bool,phase: Phase) -> Int {
        let delta = abs(deltaX) > abs(deltaY) ? deltaX : deltaY
        guard precise else { return delta == 0 ? 0 : (delta < 0 ? 1 : -1) }
        switch phase {
        case .momentum: return 0
        case .began: travelled = 0; stepped = false
        case .ended: travelled = 0; stepped = false; return 0
        case .none, .changed: break
        }
        guard !stepped else { return 0 }
        travelled += delta
        guard abs(travelled) >= Self.threshold else { return 0 }
        // A precise device that reports no phases never ends a gesture, so it is
        // treated as a run of short ones rather than locked after the first step.
        if phase == .none { let direction = travelled < 0 ? 1 : -1; travelled = 0; return direction }
        stepped = true
        return travelled < 0 ? 1 : -1
    }
}
