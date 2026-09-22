import AppKit
import SwiftUI
import QuickLookThumbnailing

/// Uses the system sidebar material so accessibility and window activation remain native.
struct NavigatorMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// A draggable selection lens backed by the system Liquid Glass renderer.
struct NavigatorTabs: View {
    @Binding var selection: Int
    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragX: CGFloat?
    private let symbols = ["folder", "magnifyingglass", "line.3.horizontal.decrease.circle"]
    private let titles = ["文件夹导航", "搜索导航", "筛选导航"]
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / 3
            let center = min(geometry.size.width - width / 2, max(width / 2, dragX ?? (CGFloat(selection) + 0.5) * width))
            ZStack(alignment:.leading) {
                Capsule().fill(.primary.opacity(0.045))
                selectionLayer(width:width,center:center)
                    .allowsHitTesting(false)
                HStack(spacing:0) {
                    ForEach(0..<3) { index in
                        Button { select(index) } label: {
                            Image(systemName:symbols[index]).font(.system(size:13,weight:.medium))
                                .foregroundStyle(selection == index ? .primary : .secondary)
                                .frame(maxWidth:.infinity,maxHeight:.infinity)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(titles[index]).accessibilityLabel(titles[index])
                            .accessibilityAddTraits(selection == index ? [.isSelected] : [])
                    }
                }
            }.contentShape(Capsule())
                .simultaneousGesture(DragGesture(minimumDistance:0)
                    .updating($dragX) { value, state, _ in state = value.location.x }
                    .onEnded { value in select(min(2,max(0,Int(value.location.x / width)))) })
                .animation(reduceMotion || dragX != nil ? nil : .snappy(duration:0.22),value:selection)
                .accessibilityElement(children:.contain)
                .accessibilityLabel("导航功能切换")
        }.frame(height:30)
    }
    @ViewBuilder private func selectionLayer(width: CGFloat, center: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing:0) {
                HStack(spacing:0) {
                    ForEach(0..<3) { index in
                        ZStack {
                            Color.clear
                            if selection == index {
                                Capsule().fill(.clear)
                                    .frame(width:width - 4,height:26)
                                    .glassEffect(.regular.interactive(),in:.capsule)
                                    .glassEffectID("navigator-selection",in:glassNamespace)
                                    .glassEffectTransition(.matchedGeometry)
                                    .scaleEffect(dragX == nil || reduceMotion ? 1 : 1.35)
                                    .offset(x:center - (CGFloat(index) + 0.5) * width)
                            }
                        }.frame(width:width,height:30)
                    }
                }
            }
            .animation(reduceMotion ? nil : .spring(response:0.25,dampingFraction:0.7),value:dragX != nil)
        } else {
            Capsule().fill(.regularMaterial)
                .frame(width:width - 4,height:26)
                .offset(x:center - width / 2 + 2)
        }
    }
    private func select(_ index: Int) { selection = index }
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
