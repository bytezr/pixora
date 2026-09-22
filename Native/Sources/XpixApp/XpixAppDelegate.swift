import AppKit

final class XpixAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Supply the Dock image directly instead of relying on LaunchServices' cached
        // asset-catalog icon while development builds replace the same app bundle.
        guard let url = Bundle.main.url(forResource: "XpixDockIcon", withExtension: "png"),
              let icon = NSImage(contentsOf: url) else { return }
        NSApplication.shared.applicationIconImage = icon
    }
}
