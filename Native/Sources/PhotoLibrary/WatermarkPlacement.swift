import CoreGraphics

/// Where a watermark sits: one of the seven positions the CLI accepts. Dragging
/// the mark across the photo picks the nearest of them rather than a free point,
/// because the exporter has no way to express a free point — a preview that let
/// one be placed would be showing something the export cannot produce.
public enum WatermarkPlacement {
    /// Reading order, which is also the order they are drawn in the 3×3 picker.
    public static let all = ["top-left","top-center","top-right",
                             "center",
                             "bottom-left","bottom-center","bottom-right"]
    /// The thirds of the frame, in view coordinates — y downwards, as a drag
    /// reports them. The middle band holds one position rather than three:
    /// `middle-left` is not something the CLI accepts.
    public static func nearest(to point: CGPoint,in size: CGSize) -> String {
        guard size.width > 0,size.height > 0 else { return "center" }
        let row = point.y < size.height / 3 ? "top" : point.y > size.height * 2 / 3 ? "bottom" : "middle"
        guard row != "middle" else { return "center" }
        let column = point.x < size.width / 3 ? "left" : point.x > size.width * 2 / 3 ? "right" : "center"
        return "\(row)-\(column)"
    }
}
