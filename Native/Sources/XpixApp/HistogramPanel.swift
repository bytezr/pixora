import SwiftUI
import PhotoLibrary

/// The sidebar's histogram section: the curve for the one selected photo, as
/// either grey (Rec. 709 luma) or the three RGB channels overlaid. While editing
/// it follows the edit — the numbers being moved are read off this curve — and
/// shows the original's only until the first render arrives.
struct HistogramPanel: View {
    @Bindable var model: LibraryModel
    @State private var histogram: Histogram?
    @State private var failure: String?
    /// A histogram states one photo's exposure. With several selected there is no
    /// single answer, so the panel says so instead of showing the first one's.
    private var subject: Asset? {
        if model.editing { return model.editingAsset }
        return model.selected.count == 1 ? model.selected.first : nil
    }
    private var shown: Histogram? { model.editing ? (model.editHistogram ?? histogram) : histogram }
    var body: some View {
        VStack(spacing:4) {
            plate
            Picker("直方图通道",selection:$model.histogramMode) {
                ForEach(HistogramMode.allCases) { mode in Text(mode.title).tag(mode) }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.mini)
                .disabled(shown == nil).accessibilityLabel("直方图通道")
        }.frame(height:ChromeMetrics.histogramPanel)
            .padding(.horizontal,12).padding(.bottom,8)
            .task(id:subject.map { "\($0.id):\($0.modified)" } ?? "") { await load() }
    }
    private var plate: some View {
        ZStack {
            RoundedRectangle(cornerRadius:8,style:.continuous).fill(.quaternary.opacity(0.5))
            if let shown {
                HistogramChart(histogram:shown,mode:model.histogramMode)
                    .padding(.horizontal,1).padding(.vertical,3)
            } else {
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(3).padding(.horizontal,8)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    private var message: String {
        if let failure { return failure }
        if model.selected.isEmpty { return "选择照片后显示直方图" }
        if model.selected.count > 1 { return "选择单张照片后显示直方图" }
        return "正在统计…"
    }
    private func load() async {
        guard let asset = subject else { histogram = nil; failure = nil; return }
        histogram = nil; failure = nil
        do {
            let result = try await model.histograms.histogram(for:asset)
            if !Task.isCancelled { histogram = result }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

/// One filled curve per channel, scaled to the tallest interior bin. Plain
/// blending in both appearances: screen or additive blending turns the three
/// channels into mud on a light plate.
struct HistogramChart: View {
    let histogram: Histogram
    let mode: HistogramMode
    var body: some View {
        Canvas(opaque:false) { context, size in
            let channels = mode.channels
            let peak = max(1,histogram.peak(channels))
            for channel in channels {
                let values = histogram.channel(channel)
                var curve = Path(), area = Path()
                area.move(to:CGPoint(x:0,y:size.height))
                for (index,value) in values.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(Histogram.bins - 1)
                    let y = size.height * (1 - min(1,CGFloat(value) / CGFloat(peak)))
                    if index == 0 { curve.move(to:CGPoint(x:x,y:y)) } else { curve.addLine(to:CGPoint(x:x,y:y)) }
                    area.addLine(to:CGPoint(x:x,y:y))
                }
                area.addLine(to:CGPoint(x:size.width,y:size.height))
                area.closeSubpath()
                context.fill(area,with:.color(color(channel).opacity(0.3)))
                context.stroke(curve,with:.color(color(channel).opacity(0.9)),lineWidth:1)
            }
        }.accessibilityElement()
            .accessibilityLabel(description)
    }
    private func color(_ channel: HistogramChannel) -> Color {
        switch channel {
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .luma: .primary
        }
    }
    /// The curve is a picture; VoiceOver gets the numbers it stands for.
    private var description: String {
        let share = histogram.tonalShare
        func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
        var text = "直方图 \(mode.title)：暗部 \(percent(share.shadows))，中间调 \(percent(share.midtones))，亮部 \(percent(share.highlights))"
        if histogram.shadowClipping >= 0.005 { text += "，暗部溢出 \(percent(histogram.shadowClipping))" }
        if histogram.highlightClipping >= 0.005 { text += "，高光溢出 \(percent(histogram.highlightClipping))" }
        return text
    }
}
