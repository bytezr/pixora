import SwiftUI
import PhotoLibrary
import XpixCore

private extension ColorGrade.CurveChannel {
    var title: String {
        switch self { case .master: "RGB"; case .luma: "亮度"; case .red: "红"; case .green: "绿"; case .blue: "蓝" }
    }
    var name: String {
        switch self { case .master: "RGB 整体"; case .luma: "亮度"; case .red: "红色"; case .green: "绿色"; case .blue: "蓝色" }
    }
    var color: Color {
        switch self { case .master, .luma: .white; case .red: .red; case .green: .green; case .blue: .blue }
    }
    var histogramChannels: [HistogramChannel] {
        switch self { case .master: [.red,.green,.blue]; case .luma: [.luma]; case .red: [.red]; case .green: [.green]; case .blue: [.blue] }
    }
}

struct CurveAdjustment: View {
    @Binding var grade: ColorGrade
    let histogram: Histogram?
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var channel: ColorGrade.CurveChannel = .master
    private var points: Binding<[ColorGrade.CurvePoint]> {
        Binding(get:{ grade[channel] },set:{ if grade[channel] != $0 { grade[channel] = $0 } })
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:0) {
                ForEach(ColorGrade.CurveChannel.allCases) { item in
                    Button { channel = item } label: {
                        Text(item.title)
                            .font(.caption.weight(channel == item ? .semibold : .regular))
                            .foregroundStyle(channel == item ? Color.orange : .secondary)
                            .frame(maxWidth:.infinity)
                            .padding(.vertical,8)
                            .contentShape(Rectangle())
                            .overlay(alignment:.bottom) {
                                if channel == item { Rectangle().fill(.orange).frame(height:1) }
                            }
                    }.buttonStyle(.plain)
                        .accessibilityLabel(item.name)
                        .accessibilityAddTraits(channel == item ? .isSelected : [])
                }
            }.background(alignment:.bottom) { Divider() }
            CurveEditor(points:points,histogram:histogram,channel:channel,onEditingChanged:onEditingChanged)
                .id(channel)
        }
    }
}

/// A single canvas for the plot keeps adding/moving anchors independent of view
/// identity. Only selection and gesture state belong here; curves remain in the grade.
private struct CurveEditor: View {
    @Binding var points: [ColorGrade.CurvePoint]
    let histogram: Histogram?
    let channel: ColorGrade.CurveChannel
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var selected: Int?
    @State private var dragging = false
    /// The plot fills the canvas: an inset left a dark band around the grid that
    /// read as a frame. The end anchors sit on the edge, half shown, as in Lightroom.
    private let inset: CGFloat = 0
    private var canDelete: Bool {
        guard let selected else { return false }
        return selected > 0 && selected < points.count - 1
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            GeometryReader { proxy in
                let plot = CGRect(origin:CGPoint(x:inset,y:inset),
                                  size:CGSize(width:max(1,proxy.size.width - 2 * inset),height:max(1,proxy.size.height - 2 * inset)))
                Canvas { context, _ in draw(in:&context,plot:plot) }
                    .background(Color(white:0.13))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0)
                        .onChanged { value in
                            if !dragging {
                                onEditingChanged(true)
                                dragging = true
                                selected = nearest(value.startLocation,in:plot)
                                if selected == nil, plot.contains(value.startLocation) {
                                    selected = PointCurve.insert(normalized(value.startLocation,in:plot),into:&points)
                                }
                            }
                            guard let selected else { return }
                            // Clicking an existing anchor selects it without snapping it
                            // to the mouse; moving starts after a small intentional drag.
                            if hypot(value.translation.width,value.translation.height) > 2 {
                                PointCurve.move(selected,to:normalized(value.location,in:plot),in:&points)
                            }
                        }
                        .onEnded { _ in dragging = false; onEditingChanged(false) })
                    .focusable()
                    .onDeleteCommand(perform:canDelete ? delete : nil)
                    .onKeyPress(keys:[.delete,.deleteForward]) { press in
                        guard press.modifiers.isEmpty, canDelete else { return .ignored }
                        delete()
                        return .handled
                    }
                    .accessibilityLabel("\(channel.name)曲线")
                    .accessibilityValue("\(points.count) 个锚点")
                    .accessibilityHint("点击添加锚点，拖动调整；选中内部锚点后按删除键")
                    .contextMenu {
                        Button("删除锚点",action:delete).disabled(!canDelete)
                        Button("重置当前通道") { reset() }
                    }
            }.frame(height:216)
                .help("点击添加锚点，拖动调整；选中后按 Delete 或右键删除")
                .onDisappear { if dragging { onEditingChanged(false) } }
            HStack(spacing:8) {
                Text("输入：\(selectedPoint.map { String(Int(($0.x * 255).rounded())) } ?? "--")")
                Text("输出：\(selectedPoint.map { String(Int(($0.y * 255).rounded())) } ?? "--")")
                Spacer(minLength:0)
                Button(action:delete) { Image(systemName:"minus.circle") }
                    .disabled(!canDelete).help("删除选中锚点（Delete）")
                    .accessibilityLabel("删除选中锚点")
                Button(action:reset) { Image(systemName:"arrow.uturn.backward") }
                    .disabled(points == ColorGrade.CurvePoint.linear)
                    .help("重置\(channel.name)通道").accessibilityLabel("重置当前通道")
                Menu {
                    ForEach(CurvePreset.allCases) { preset in
                        Button(preset.rawValue) { selected = nil; points = preset.points }
                    }
                } label: { Image(systemName:"ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("曲线预设").accessibilityLabel("曲线预设")
            }.font(.caption2).monospacedDigit().foregroundStyle(.secondary).buttonStyle(.plain)
                .padding(.horizontal,8).padding(.bottom,4)

        }
        .onChange(of:points.count) { _, _ in
            if let selected, !points.indices.contains(selected) { self.selected = nil }
        }
    }
    private var selectedPoint: ColorGrade.CurvePoint? {
        guard let selected, points.indices.contains(selected) else { return nil }
        return points[selected]
    }
    private func reset() { selected = nil; points = ColorGrade.CurvePoint.linear }
    private func delete() {
        guard let selected else { return }
        if PointCurve.remove(selected,from:&points) { self.selected = nil }
    }
    private func normalized(_ location: CGPoint,in plot: CGRect) -> ColorGrade.CurvePoint {
        ColorGrade.CurvePoint(x:Float(min(1,max(0,(location.x - plot.minX) / plot.width))),
                             y:Float(min(1,max(0,1 - (location.y - plot.minY) / plot.height))))
    }
    private func position(_ point: ColorGrade.CurvePoint,in plot: CGRect) -> CGPoint {
        CGPoint(x:plot.minX + CGFloat(point.x) * plot.width,y:plot.maxY - CGFloat(point.y) * plot.height)
    }
    private func nearest(_ location: CGPoint,in plot: CGRect) -> Int? {
        points.indices.min(by:{ distance($0,location,plot) < distance($1,location,plot) })
            .flatMap { distance($0,location,plot) <= 12 ? $0 : nil }
    }
    private func distance(_ index: Int,_ location: CGPoint,_ plot: CGRect) -> CGFloat {
        let p = position(points[index],in:plot)
        return hypot(p.x - location.x,p.y - location.y)
    }
    private func draw(in context: inout GraphicsContext,plot: CGRect) {
        if let histogram {
            let channels = channel.histogramChannels
            let peak = CGFloat(max(1,histogram.peak(channels)))
            for component in channels {
                let bins = histogram.channel(component)
                let color: Color
                switch component { case .red: color = .red; case .green: color = .green; case .blue: color = Color(red:0.45,green:0.5,blue:1); case .luma: color = .white }
                var area = Path(), line = Path()
                area.move(to:CGPoint(x:plot.minX,y:plot.maxY))
                for (index,count) in bins.enumerated() {
                    let p = CGPoint(x:plot.minX + plot.width * CGFloat(index) / 255,
                                    y:plot.maxY - plot.height * min(1,CGFloat(count) / peak))
                    if index == 0 { line.move(to:p) } else { line.addLine(to:p) }
                    area.addLine(to:p)
                }
                area.addLine(to:CGPoint(x:plot.maxX,y:plot.maxY)); area.closeSubpath()
                context.fill(area,with:.color(color.opacity(0.08)))
                context.stroke(line,with:.color(color.opacity(0.85)),lineWidth:0.75)
            }
        }
        var grid = Path()
        grid.addRect(plot)
        for i in 1..<4 {
            let x = plot.minX + plot.width * CGFloat(i) / 4, y = plot.minY + plot.height * CGFloat(i) / 4
            grid.move(to:CGPoint(x:x,y:plot.minY)); grid.addLine(to:CGPoint(x:x,y:plot.maxY))
            grid.move(to:CGPoint(x:plot.minX,y:y)); grid.addLine(to:CGPoint(x:plot.maxX,y:y))
        }
        context.stroke(grid,with:.color(.white.opacity(0.08)),lineWidth:0.5)
        if !PointCurve.isIdentity(points) {
            var diagonal = Path()
            diagonal.move(to:CGPoint(x:plot.minX,y:plot.maxY)); diagonal.addLine(to:CGPoint(x:plot.maxX,y:plot.minY))
            context.stroke(diagonal,with:.color(.white.opacity(0.3)),style:StrokeStyle(lineWidth:0.5,dash:[3,3]))
        }
        let function = ColorGrade.curveFunction(points)
        var curve = Path()
        for step in 0...256 {
            let x = Double(step) / 256
            let p = CGPoint(x:plot.minX + plot.width * x,y:plot.maxY - plot.height * function(x))
            if step == 0 { curve.move(to:p) } else { curve.addLine(to:p) }
        }
        context.stroke(curve,with:.color(channel.color.opacity(0.65)),lineWidth:1)
        for (index,point) in points.enumerated() {
            let p = position(point,in:plot), radius: CGFloat = selected == index ? 3 : 2.5
            let anchor = Path(CGRect(x:p.x - radius,y:p.y - radius,width:radius * 2,height:radius * 2))
            if selected == index { context.fill(anchor,with:.color(.orange)) }
            context.stroke(anchor,with:.color(.orange),lineWidth:1)
        }
    }
}

private enum CurvePreset: String, CaseIterable, Identifiable {
    case linear = "线性", soft = "轻微 S", strong = "强 S", fade = "褪色"
    var id: Self { self }
    var points: [ColorGrade.CurvePoint] {
        let ys: [Float]
        switch self {
        case .linear: return ColorGrade.CurvePoint.linear
        case .soft: ys = [0,0.22,0.5,0.78,1]
        case .strong: ys = [0,0.17,0.5,0.84,1]
        case .fade: ys = [0.12,0.3,0.52,0.76,0.97]
        }
        return ys.enumerated().map { ColorGrade.CurvePoint(x:Float($0.offset) / Float(ys.count - 1),y:$0.element) }
    }
}
