import SwiftUI
import PhotoLibrary
import XpixCore

enum ManualMaskTool: String, CaseIterable, Identifiable {
    case brush, smartBrush, aiBrush, eraser, rectangle, ellipse, rectangleGradient, radialGradient
    var id: String { rawValue }
    var isBrush: Bool { self == .brush || self == .smartBrush || self == .aiBrush || self == .eraser }
    var gradientKind: MaskGradient.Kind? { self == .rectangleGradient ? .rectangle : self == .radialGradient ? .radial : nil }
    var title: String { switch self { case .brush: "画笔"; case .smartBrush: "智能画笔"; case .aiBrush: "AI 画笔"; case .eraser: "橡皮擦"; case .rectangle: "矩形"; case .ellipse: "椭圆"; case .rectangleGradient: "矩形渐变"; case .radialGradient: "圆形渐变" } }
}

struct MaskControls: View {
    @Binding var masks: [LocalMask]
    @Binding var selected: UUID?
    @Binding var tool: ManualMaskTool
    @Binding var erasing: Bool
    @Binding var tolerance: Float
    @Binding var brushSize: Double
    @Binding var eraserHardness: Float
    @Binding var eraserStrength: Float
    @Binding var showOverlay: Bool
    var busy: Bool
    var canUndo: Bool
    var canRedo: Bool
    var undo: () -> Void
    var redo: () -> Void
    var createSmart: (PhotoMaskService.Kind) -> Void
    var finish: () -> Void
    @State private var renaming = false
    private var chosen: LocalMask? { masks.first { $0.id == selected } }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:12) {
                Label("图层与蒙版",systemImage:"square.3.layers.3d").fontWeight(.semibold)
                Menu {
                    ForEach(PhotoMaskService.Kind.allCases,id:\.self) { kind in
                        Button("选择" + kind.title) { createSmart(kind) }
                    }
                    Divider()
                    ForEach(ManualMaskTool.allCases) { item in
                        Button(item.title) { createManual(item) }
                            .disabled(item == .eraser && chosen == nil)
                    }
                } label: { Label("新建",systemImage:"plus") }
                    .disabled(busy).help("新建智能或手动蒙版").accessibilityLabel("新建蒙版")
                if busy { ProgressView().controlSize(.small).accessibilityLabel("正在识别选区") }
                if chosen != nil {
                    Picker("当前蒙版",selection:$selected) {
                        ForEach(masks) { mask in Text(mask.name).tag(Optional(mask.id)) }
                    }.labelsHidden().frame(maxWidth:160)
                    Button { renaming = true } label: { Image(systemName:"pencil") }
                        .help("重命名蒙版").accessibilityLabel("重命名蒙版")
                        .popover(isPresented:$renaming) {
                            VStack(alignment:.leading,spacing:12) {
                                Text("蒙版名称").font(.headline)
                                TextField("蒙版名称",text:value(\.name,fallback:"蒙版"))
                                    .onSubmit { renaming = false }
                                Button("完成") { renaming = false }
                            }.padding(16).frame(width:240)
                        }
                    Toggle("启用",isOn:value(\.enabled,fallback:true))
                }
                Spacer(minLength:0)
                Button(action:undo) { Label("撤销编辑",systemImage:"arrow.uturn.backward") }.labelStyle(.iconOnly)
                    .disabled(!canUndo).help("撤销上一步 ⌘Z")
                Button(action:redo) { Label("重做编辑",systemImage:"arrow.uturn.forward") }.labelStyle(.iconOnly)
                    .disabled(!canRedo).help("重做上一步 ⇧⌘Z")
                SecondaryToolDoneButton(title:"完成蒙版",action:finish)
            }
            if chosen != nil {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:16) { selectionControls; strengthControls }
                    VStack(alignment:.leading,spacing:12) { selectionControls; strengthControls }
                }
                HStack(spacing:12) {
                    Toggle("显示选区",isOn:$showOverlay)
                    Toggle("反转",isOn:value(\.inverted,fallback:false))
                    Spacer(minLength:0)
                    Button(role:.destructive) {
                        masks.removeAll { $0.id == selected }; selected = masks.last?.id
                    } label: { Image(systemName:"trash") }
                        .help("删除当前蒙版").accessibilityLabel("删除当前蒙版").disabled(busy)
                }
                if tool == .eraser {
                    Text("拖动橡皮擦精修当前蒙版；原图不变，可撤销。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                } else if tool == .aiBrush {
                    Text("划过主体后自动选中整个主体；划过多个主体可合并选区。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                } else if tool.gradientKind != nil {
                    Text("拖动确定渐变范围，中心最强、向边缘逐渐减弱；反转可选择范围外。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            } else if !busy {
                Text("新建蒙版后在照片上绘制选区，使用右侧工具调色。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
        .onChange(of:tool) { old,item in
            if item == .eraser { erasing = true }
            else if old == .eraser { erasing = false }
        }

    }
    private var selectionControls: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) { toolPickers; brushOptions }
            VStack(alignment:.leading,spacing:12) { toolPickers; brushOptions }
        }
    }
    private var toolPickers: some View {
        HStack(spacing:12) {
            ViewThatFits(in:.horizontal) {
                Picker("选区工具",selection:$tool) {
                    ForEach(ManualMaskTool.allCases) { item in Text(item.title).tag(item) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("选区工具",selection:$tool) {
                    ForEach(ManualMaskTool.allCases) { item in Text(item.title).tag(item) }
                }.pickerStyle(.menu).frame(width:190)
            }
            if tool != .eraser {
                Picker("选区操作",selection:$erasing) {
                    Text("添加").tag(false); Text("擦除").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }
    @ViewBuilder private var brushOptions: some View {
        if tool == .smartBrush {
            HStack(spacing:4) {
                Text("容差")
                Slider(value:$tolerance,in:0...100).frame(width:80).accessibilityLabel("智能画笔容差")
                Text("\(Int(tolerance))").monospacedDigit().frame(width:28,alignment:.trailing)
            }.help("容差越大，选区可包含的颜色变化越多；明显边界仍会阻止扩展")
        } else if tool == .brush || tool == .eraser {
            HStack(spacing:4) {
                Text("大小")
                Slider(value:$brushSize,in:1...30).frame(width:64).accessibilityLabel(tool == .eraser ? "橡皮擦大小" : "画笔大小")
                Text("\(Int(brushSize))%").monospacedDigit().frame(width:28,alignment:.trailing)
            }
            if tool == .eraser {
                HStack(spacing:12) {
                    brushParameter("硬度",value:$eraserHardness)
                    brushParameter("强度",value:$eraserStrength)
                }
            }
        }
    }
    private func brushParameter(_ title: String,value: Binding<Float>) -> some View {
        HStack(spacing:4) {
            Text(title)
            Slider(value:value,in:0...100).frame(width:64).accessibilityLabel("橡皮擦" + title)
            Text("\(Int(value.wrappedValue))%").monospacedDigit().frame(width:32,alignment:.trailing)
        }
    }
    private var strengthControls: some View {
        HStack(spacing:12) {
            slider("不透明度",\.opacity,range:0...100,fallback:100)
            slider("羽化",\.feather,range:0...100)
        }
    }
    private func createManual(_ item: ManualMaskTool) {
        if item == .eraser {
            guard chosen != nil else { return }
            tool = .eraser; erasing = true; showOverlay = true
            return
        }
        let mask = LocalMask(name:item.title + " \(masks.count + 1)")
        masks.append(mask); selected = mask.id; tool = item; erasing = item == .eraser; showOverlay = true
    }
    private func value<T>(_ key: WritableKeyPath<LocalMask,T>,fallback: T) -> Binding<T> {
        Binding(get:{ chosen?[keyPath:key] ?? fallback },set:{ newValue in
            guard let index = masks.firstIndex(where:{ $0.id == selected }) else { return }
            masks[index][keyPath:key] = newValue
        })
    }
    private func slider(_ title: String,_ key: WritableKeyPath<LocalMask,Float>,range: ClosedRange<Float>,fallback: Float = 0) -> some View {
        let binding = value(key,fallback:fallback)
        return HStack(spacing:4) {
            Text(title).fixedSize()
            Slider(value:binding,in:range).frame(width:80).accessibilityLabel(title)
            Text("\(Int(binding.wrappedValue))%")
                .monospacedDigit().frame(width:32,alignment:.trailing)
        }
    }
}

/// Draws in the displayed frame; committed vertices are mapped to source space.
struct ManualMaskCanvas: View {
    var frame: CGRect
    var overlay: NSImage?
    var tool: ManualMaskTool
    var brushSize: Double
    var sourceSize: CGSize
    var grade: ColorGrade
    var erasing: Bool
    var eraserHardness: Float
    var eraserStrength: Float
    var commit: (MaskStroke) -> Void
    var drawingChanged: (Bool) -> Void
    var smartSelection: ([MaskPoint], Bool) -> Void
    var aiSelection: ([MaskPoint], Bool) -> Void
    @GestureState private var drawing = false
    @State private var cursorInside = false
    @State private var points: [CGPoint] = []
    var body: some View {
        ZStack {
            if let overlay {
                Image(nsImage:overlay).resizable().interpolation(.high).allowsHitTesting(false)
            }
            Canvas { context,size in
                guard let first = points.first,let last = points.last else { return }
                let color: Color = erasing ? .white : .red
                var path = Path()
                if tool.isBrush {
                    path.move(to:first)
                    for point in points.dropFirst() { path.addLine(to:point) }
                    let radius = diameter(size) / 2
                    if points.count == 1 { path.addEllipse(in:CGRect(x:first.x-radius,y:first.y-radius,width:radius*2,height:radius*2)); context.fill(path,with:.color(color.opacity(0.5))) }
                    else { context.stroke(path,with:.color(color.opacity(0.5)),style:StrokeStyle(lineWidth:radius*2,lineCap:.round,lineJoin:.round)) }
                } else if let kind = tool.gradientKind {
                    let rect = rectangle(first,last)
                    context.blendMode = .copy
                    for level in 1...64 {
                        let scale = 1-CGFloat(level)/65
                        let ring = CGRect(x:rect.midX-rect.width*scale/2,y:rect.midY-rect.height*scale/2,
                                          width:rect.width*scale,height:rect.height*scale)
                        let contour = kind == .rectangle ? Path(ring) : Path(ellipseIn:ring)
                        context.fill(contour,with:.color(color.opacity(Double(level)/128)))
                    }
                    context.blendMode = .normal
                    let outline = kind == .rectangle ? Path(rect) : Path(ellipseIn:rect)
                    context.stroke(outline,with:.color(color),lineWidth:1)
                } else {
                    let rect = rectangle(first,last)
                    if tool == .rectangle { path.addRect(rect) } else { path.addEllipse(in:rect) }
                    context.fill(path,with:.color(color.opacity(0.4)))
                    context.stroke(path,with:.color(color),lineWidth:1)
                }
            }.allowsHitTesting(false)
        }
        .frame(width:frame.width,height:frame.height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0)
            .updating($drawing) { _,active,_ in active = true }
            .onChanged { value in
                if tool.isBrush { currentCursor.set() }
                let size = frame.size
                let point = CGPoint(x:min(size.width,max(0,value.location.x)),y:min(size.height,max(0,value.location.y)))
                if points.isEmpty { points = [value.startLocation] }
                if tool.isBrush { points.append(point) } else { points = [points[0],point] }
            }
            .onEnded { _ in
                defer { points = [] }
                guard !points.isEmpty,sourceSize.width > 0,frame.width > 0,frame.height > 0 else { return }
                if tool == .smartBrush || tool == .aiBrush {
                    let mapped = points.map {
                        grade.sourcePoint(MaskPoint(x:$0.x / frame.width,y:$0.y / frame.height),size:sourceSize)
                    }
                    if tool == .aiBrush { aiSelection(mapped,erasing) }
                    else { smartSelection(mapped,erasing) }
                    return
                }
                if let kind = tool.gradientKind,let first = points.first,let last = points.last {
                    let bounds = rectangle(first,last)
                    guard bounds.width >= 1,bounds.height >= 1 else { return }
                    let gradient = MaskGradient(kind:kind,
                                                start:MaskPoint(x:first.x/frame.width,y:first.y/frame.height),
                                                end:MaskPoint(x:last.x/frame.width,y:last.y/frame.height),geometry:grade)
                    commit(MaskStroke(erasing:erasing,gradient:gradient))
                    return
                }
                if tool == .eraser {
                    let radius = diameter(frame.size)/2
                    let dabs = brushCentres(size:frame.size).map { centre in
                        MaskGradient(kind:.radial,
                                     start:MaskPoint(x:(centre.x-radius)/frame.width,y:(centre.y-radius)/frame.height),
                                     end:MaskPoint(x:(centre.x+radius)/frame.width,y:(centre.y+radius)/frame.height),
                                     geometry:grade,hardness:eraserHardness)
                    }
                    commit(MaskStroke(erasing:true,brush:MaskBrush(dabs:dabs,strength:eraserStrength)))
                    return
                }
                let polygons = polygons(size:frame.size)
                guard !polygons.isEmpty else { return }
                let mapped = polygons.map { polygon in polygon.map {
                    grade.sourcePoint(MaskPoint(x:$0.x / frame.width,y:$0.y / frame.height),size:sourceSize)
                } }
                commit(MaskStroke(polygons:mapped,erasing:erasing))
            })
        .position(x:frame.midX,y:frame.midY)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                if !cursorInside { currentCursor.push(); cursorInside = true }
                else { currentCursor.set() }
            case .ended:
                restoreCursor()
            }
        }
        .onChange(of:drawing) { _,active in
            drawingChanged(active && tool.isBrush)
            if !active { points = [] }
        }
        .onChange(of:tool) { _,_ in
            if cursorInside { currentCursor.set() }
            drawingChanged(drawing && tool.isBrush)
        }
        .onChange(of:erasing) { _,_ in if cursorInside { currentCursor.set() } }
        .onDisappear { restoreCursor(); drawingChanged(false) }
        .accessibilityLabel("手动选区画布")
        .help("拖动\(erasing ? "擦除" : "添加")\(tool.title)选区")
    }
    private var currentCursor: NSCursor {
        tool.isBrush ? ((erasing || tool == .eraser) ? Self.eraserCursor : Self.brushCursor) : .crosshair
    }
    private static let brushCursor = makeCursor(symbol:"paintbrush.pointed.fill")
    private static let eraserCursor = makeCursor(symbol:"eraser.fill")
    private static func makeCursor(symbol: String) -> NSCursor {
        guard let glyph = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:20,weight:.regular))?
            .withSymbolConfiguration(.init(paletteColors:[.black])) else { return .crosshair }
        let image = NSImage(size:NSSize(width:28,height:28),flipped:false) { _ in
            // A light outline keeps the dark brush visible over both light and dark pixels.
            let shadow = NSShadow()
            shadow.shadowColor = .white; shadow.shadowBlurRadius = 2; shadow.shadowOffset = .zero
            shadow.set()
            glyph.draw(in:NSRect(x:4,y:4,width:20,height:20))
            return true
        }
        return NSCursor(image:image,hotSpot:NSPoint(x:4,y:24))
    }
    private func restoreCursor() {
        guard cursorInside else { return }
        NSCursor.pop(); cursorInside = false
    }
    private func diameter(_ size: CGSize) -> CGFloat { (tool == .smartBrush || tool == .aiBrush) ? 6 : max(size.width,size.height) * brushSize / 100 }
    private func rectangle(_ a: CGPoint,_ b: CGPoint) -> CGRect {
        CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
    }
    private func ellipse(_ rect: CGRect) -> [CGPoint] {
        (0..<64).map { i in
            let angle = Double(i) * .pi * 2 / 64
            return CGPoint(x:rect.midX + cos(angle) * rect.width / 2,y:rect.midY + sin(angle) * rect.height / 2)
        }
    }
    private func polygons(size: CGSize) -> [[CGPoint]] {
        guard let first = points.first,let last = points.last else { return [] }
        if tool == .ellipse {
            let rect = rectangle(first,last); return rect.width >= 1 && rect.height >= 1 ? [ellipse(rect)] : []
        }
        if tool == .rectangle {
            let rect = rectangle(first,last)
            guard rect.width >= 1,rect.height >= 1 else { return [] }
            // Subdivide edges so lens correction maps the entire boundary.
            let corners = [CGPoint(x:rect.minX,y:rect.minY),CGPoint(x:rect.maxX,y:rect.minY),CGPoint(x:rect.maxX,y:rect.maxY),CGPoint(x:rect.minX,y:rect.maxY)]
            return [(0..<4).flatMap { edge in (0..<16).map { i in
                let a = corners[edge], b = corners[(edge+1)%4], t = CGFloat(i)/16
                return CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t)
            } }]
        }
        let d = diameter(size)
        return brushCentres(size:size).map { ellipse(CGRect(x:$0.x-d/2,y:$0.y-d/2,width:d,height:d)) }
    }
    private func brushCentres(size: CGSize) -> [CGPoint] {
        guard let first = points.first else { return [] }
        let d = diameter(size), spacing = max(1,d/4)
        var centres = [first]
        for (a,b) in zip(points,points.dropFirst()) {
            let steps = max(1,Int(ceil(hypot(b.x-a.x,b.y-a.y)/spacing)))
            for i in 1...steps {
                let t = CGFloat(i)/CGFloat(steps)
                centres.append(CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t))
            }
        }
        return centres
    }
}
