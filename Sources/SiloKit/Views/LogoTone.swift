import AppKit

/// Whether a transparent title logo is drawn mostly in dark ink, so the Dashboard gives it a light halo.
enum LogoTone {
    /// The visible pixels' mean brightness (alpha-weighted, sampled at 64×64) below `threshold`. Brightness is the
    /// brightest channel (HSV value), so a saturated red logo (God of War 0.57, Devil May Cry 5 0.57) counts as light;
    /// measured 2026-12-19: Forza Horizon 6 0.46, RESIDENT EVIL requiem 0.46, Batman: Arkham Origins 0.27 are dark.
    static func isDark(_ image: NSImage, threshold: Double = 0.5) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        return meanBrightness(cg).map { $0 < threshold } ?? false
    }

    /// nil when the image has (almost) no visible pixels.
    static func meanBrightness(_ cg: CGImage) -> Double? {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var weighted = 0.0, alphaSum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255
            guard a > 0.05 else { continue }
            // Premultiplied: un-premultiply before weighing.
            let r = Double(pixels[i]) / 255 / a, g = Double(pixels[i + 1]) / 255 / a, b = Double(pixels[i + 2]) / 255 / a
            weighted += max(r, g, b) * a
            alphaSum += a
        }
        return alphaSum > 1 ? weighted / alphaSum : nil
    }
}
