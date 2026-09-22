import AppKit

final class XpixAppDelegate: NSObject, NSApplicationDelegate {
    // The icon comes from `AppIcon.icon`, which macOS 26 renders itself: shape, grid
    // inset, shadow and the light, dark and tinted variants. Assigning
    // `applicationIconImage` here replaced all of that with one flat bitmap, which is
    // what made the icon sit oversized in the Dock and in ⌘-Tab.
}
