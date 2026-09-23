import CoreGraphics

/// The anchor a watermark is measured from: one of the seven positions the CLI
/// accepts. A drag is free — it accumulates `offset_x` / `offset_y`, which the
/// exporter does express — and on release the nearest of these names takes over
/// as the anchor, with the remainder left in the offset. So the name stays
/// meaningful and the offset stays small, without rounding the aim away.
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
