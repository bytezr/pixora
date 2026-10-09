import AppKit
import SwiftUI
import QuickLookThumbnailing

/// The work surface is a plain content canvas — white in light appearance, near-black
/// in dark. Photos are judged against it, so it stays opaque while the chrome floating
/// above it is glass.
enum ContentCanvas {
    static var color: Color { Color(nsColor:.textBackgroundColor) }
}

/// Sidebar animation changes the detail width continuously. Keep that geometry
/// here instead of publishing it into the library view's state on every frame.
/// The prebuilt columns retain their identity as the workspace resizes.
struct LibraryWorkspace<Browse: View, Drawers: View>: View {
    let away: Bool
    let browse: Browse
    let drawers: Drawers
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment:.trailing) {
                ContentCanvas.color.ignoresSafeArea(edges:.top)
                browse.offset(x:away ? -geometry.size.width : 0)
                drawers
            }.frame(width:geometry.size.width,height:geometry.size.height)
        }
    }
}

/// The status bar is chrome, not canvas: an opaque window background, so no photo
/// ever shows through the counts.
enum StatusCanvas {
    static var color: Color { Color(nsColor:.windowBackgroundColor) }
}

/// Liquid Glass on macOS 26+, the system material on macOS 14/15. Every call site
/// goes through here so there is exactly one availability check to audit.
private struct GlassBackground<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular,in:shape)
        } else {
            content.background(.regularMaterial,in:shape)
        }
    }
}

/// Sibling glass elements must share a container so the system merges and animates
/// them as one instead of stacking independent effects.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    var body: some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing:spacing) { content } }
        else { content }
    }
}

extension View {
    func glassBar<S: Shape>(_ shape: S) -> some View { modifier(GlassBackground(shape:shape)) }
}

/// Shared chrome for secondary operations, whether a single row or an expanded tool panel.
private struct SecondaryToolPanel: ViewModifier {
    var compact: Bool
    var maximumWidth: CGFloat?
    func body(content: Content) -> some View {
        content
            .font(.caption).controlSize(.small).buttonStyle(.borderless)
            .padding(.horizontal,16).padding(.vertical,compact ? 0 : 16)
            .frame(height:compact ? ChromeMetrics.markingHeight : nil)
            .frame(maxWidth:maximumWidth ?? .infinity)
            .glassBar(RoundedRectangle(cornerRadius:16))
            .padding(.horizontal,ChromeMetrics.margin).padding(.top,ChromeMetrics.gap)
    }
}

extension View {
    func secondaryToolPanel(compact: Bool = false,maximumWidth: CGFloat? = 760) -> some View {
        modifier(SecondaryToolPanel(compact:compact,maximumWidth:maximumWidth))
    }
}

struct SecondaryToolDoneButton: View {
    let title: String
    var action: () -> Void
    var body: some View {
        Button(action:action) { Label("完成",systemImage:"checkmark").foregroundStyle(Color.accentColor) }
            .help("\(title) Esc").accessibilityLabel(title)
    }
}

struct SystemFolderIcon: View {
    let path: String
    @State private var image: NSImage?
    @State private var revision = UUID()
    var body: some View {
        Group {
            if let image { Image(nsImage:image).resizable().interpolation(.high) }
            else { Image(systemName:"folder") }
        }.frame(width:18,height:18)
            .task(id:path + revision.uuidString) {
                let loaded = await FolderIconLoader.image(path:path,size:32)
                if !Task.isCancelled { image = loaded }
            }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                revision = UUID()
            }
    }
}

/// Quick Look renders Finder's modern folder colors and decorations; NSWorkspace
/// remains a fallback for unavailable files or failed icon generation.
@MainActor enum FolderIconLoader {
    static func image(path: String, size: CGFloat) async -> NSImage {
        let request = QLThumbnailGenerator.Request(fileAt:URL(fileURLWithPath:path),
            size:CGSize(width:size,height:size),scale:2,representationTypes:.icon)
        request.iconMode = true
        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for:request)
            return representation.nsImage
        } catch {
            return NSWorkspace.shared.icon(forFile:path)
        }
    }
}

/// The floating bars overlay the grid, so their heights are also the scroll view's
/// content insets. One definition keeps the photos from hiding under the glass.
enum ChromeMetrics {
    static let margin: CGFloat = 12
    static let gap: CGFloat = 8
    static let markingHeight: CGFloat = 34
    /// The status bar is fixed below the content, not floating over it, so it only
    /// has to be tall enough for one line of text and the mini slider.
    static let statusHeight: CGFloat = 24
    /// Height of the gallery's filmstrip: one row of cells plus the section inset.
    static let filmstripThumbnail: CGFloat = 84
    static var filmstrip: CGFloat { filmstripThumbnail + 28 + 16 }
    static var top: CGFloat { gap + markingHeight + gap }
    /// Only the marking bar floats now; nothing overlaps the bottom of the grid.
    static var bottom: CGFloat { gap }
    /// The sidebar's stacked panels. Fixed heights: a panel that grew with the
    /// selection would shove the folder tree every time a photo was clicked.
    static let panelHeader: CGFloat = 28
    static let infoPanel: CGFloat = 216
    /// The curve plus the mini channel picker under it.
    static let histogramPanel: CGFloat = 124
}

/// A collapsible sidebar section: a header that toggles it, and content that
/// occupies no space at all while collapsed. Sections live in the sidebar's
/// bottom bar inset so the column's root view stays the navigator — wrapping
/// the column in a `VStack` loses the automatic sidebar material. The headers
/// separate the sections on their own; no rules are drawn between them.
struct SidebarPanel<Content: View>: View {
    let title: String
    let symbol: String
    @Binding var expanded: Bool
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing:0) {
            header
            if expanded { content }
        }
    }
    private var header: some View {
        Button {
            if reduceMotion { expanded.toggle() } else { withAnimation(.smooth(duration:0.22)) { expanded.toggle() } }
        } label: {
            HStack(spacing:6) {
                Image(systemName:"chevron.right").font(.system(size:9,weight:.bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Label(title,systemImage:symbol).font(.caption.weight(.semibold))
                Spacer(minLength:0)
            }.foregroundStyle(.secondary)
                .padding(.horizontal,12).frame(height:ChromeMetrics.panelHeader)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(expanded ? "折叠\(title)" : "展开\(title)")
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
    }
}
