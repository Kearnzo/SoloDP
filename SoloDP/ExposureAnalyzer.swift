import CoreVideo

/// Live exposure statistics for a single frame.
///
/// These mirror the diagnostics shown by the app the user was previously using
/// (mean luma, % clipped, centre vs corner) so it's easy to compare.
struct FrameStats: Equatable {
    /// Mean luminance (0...255) measured *only* inside the bright dermatoscope disc.
    var centerLuma: Int = 0
    /// Mean luminance (0...255) of the surrounding (dark) corners.
    var cornerLuma: Int = 0
    /// Percentage of pixels inside the disc that are blown out (luma >= 250).
    var clippedPercent: Double = 0

    // Mirrored capture parameters, filled in by the camera model.
    var iso: Float = 0
    var shutterText: String = "—"
    var bias: Float = 0

    /// Difference between centre and corner — a large value means the meter is
    /// being "fooled by dark corners".
    var contrast: Int { centerLuma - cornerLuma }
}

/// Computes luminance statistics from a captured video frame.
///
/// The dermatoscope produces a bright circle in the middle of the frame with
/// dark corners. We measure the centre disc separately from the corners so the
/// camera can be exposed for the part that actually matters.
enum ExposureAnalyzer {

    /// Fraction of the smaller image dimension used as the radius of the
    /// "centre disc" we treat as the illuminated field.
    static let discRadiusFraction = 0.35

    /// A pixel at or above this luma is considered clipped (blown out).
    static let clipThreshold: UInt8 = 250

    /// Analyze the luma (Y) plane of a bi-planar 420 pixel buffer.
    static func analyze(_ pixelBuffer: CVPixelBuffer) -> (center: Int, corner: Int, clipped: Double) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        guard width > 0, height > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
            return (0, 0, 0)
        }
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cx = Double(width) / 2.0
        let cy = Double(height) / 2.0
        let radius = Double(min(width, height)) * discRadiusFraction
        let radiusSq = radius * radius

        // Sample roughly a 200x200 grid for speed regardless of resolution.
        let step = max(1, min(width, height) / 200)

        var centerSum = 0, centerCount = 0, clippedCount = 0
        var cornerSum = 0, cornerCount = 0

        var y = 0
        while y < height {
            let row = ptr + y * rowBytes
            let dy = Double(y) - cy
            var x = 0
            while x < width {
                let v = row[x]
                let dx = Double(x) - cx
                if dx * dx + dy * dy <= radiusSq {
                    centerSum += Int(v)
                    centerCount += 1
                    if v >= clipThreshold { clippedCount += 1 }
                } else {
                    cornerSum += Int(v)
                    cornerCount += 1
                }
                x += step
            }
            y += step
        }

        let center = centerCount > 0 ? centerSum / centerCount : 0
        let corner = cornerCount > 0 ? cornerSum / cornerCount : 0
        let clipped = centerCount > 0 ? Double(clippedCount) / Double(centerCount) * 100.0 : 0
        return (center, corner, clipped)
    }
}
