import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Generates equirectangular (2:1) test scenes that 360 viewers render as a sphere.
public enum EquirectImage {
    public static func scene(width: Int, height: Int, stamp: String?) -> CGImage {
        let ctx = context(width, height)
        let w = CGFloat(width), h = CGFloat(height)

        // Sky (top half; CoreGraphics' origin is bottom-left) and ground.
        let sky = gradient([(0.05, 0.20, 0.55), (0.65, 0.82, 0.97)])
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h / 2), options: [])
        let ground = gradient([(0.42, 0.50, 0.30), (0.25, 0.20, 0.13)])
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: h / 2))
        ctx.drawLinearGradient(ground, start: CGPoint(x: 0, y: h / 2), end: .zero, options: [])
        ctx.restoreGState()

        // Grid every 15°: 24 columns of longitude, 12 rows of latitude.
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
        ctx.setLineWidth(max(1, h / 900))
        for k in 0...24 {
            let x = w * CGFloat(k) / 24
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h))
        }
        for k in 0...12 {
            let y = h * CGFloat(k) / 12
            ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y))
        }
        ctx.strokePath()

        // Horizon.
        ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0.2, alpha: 0.9))
        ctx.setLineWidth(max(2, h / 300))
        ctx.move(to: CGPoint(x: 0, y: h / 2)); ctx.addLine(to: CGPoint(x: w, y: h / 2))
        ctx.strokePath()

        // Direction labels at their yaw angles; the image centre is the camera's front.
        let labelSize = max(8, h / 18)
        let labelY = h / 2 + h / 24
        for (text, x) in [("FRONT", w / 2), ("RIGHT", w * 3 / 4), ("LEFT", w / 4), ("BACK", 0), ("BACK", w)] {
            drawText(ctx, text, centerX: x, y: labelY, size: labelSize, color: CGColor(gray: 1, alpha: 1))
        }

        if let stamp {
            let size = max(8, h / 22)
            let y = h / 2 - h / 7
            let width = textWidth(stamp, size: size)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
            ctx.fill(CGRect(x: w / 2 - width / 2 - size / 2, y: y - size * 0.45, width: width + size, height: size * 1.7))
            drawText(ctx, stamp, centerX: w / 2, y: y, size: size, color: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        }
        return ctx.makeImage()!
    }

    /// JPEG with TIFF Make/Model and Google Photo Sphere (GPano) XMP so viewers treat it as 360°.
    public static func jpeg(_ image: CGImage, model: String, quality: Double = 0.85) -> Data {
        let meta = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(meta, "http://ns.google.com/photos/1.0/panorama/" as CFString,
                                                  "GPano" as CFString, nil)
        let w = "\(image.width)", h = "\(image.height)"
        let pano: [(String, String)] = [
            ("ProjectionType", "equirectangular"), ("UsePanoramaViewer", "True"),
            ("FullPanoWidthPixels", w), ("FullPanoHeightPixels", h),
            ("CroppedAreaImageWidthPixels", w), ("CroppedAreaImageHeightPixels", h),
            ("CroppedAreaLeftPixels", "0"), ("CroppedAreaTopPixels", "0"),
        ]
        for (key, value) in pano {
            CGImageMetadataSetValueWithPath(meta, nil, "GPano:\(key)" as CFString, value as CFString)
        }
        CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFMake, "RICOH" as CFString)
        CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFModel, model as CFString)

        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImageAndMetadata(dest, image, meta, options as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    /// One live-view frame: the scene turned by `yaw` (fraction of a full turn) plus a clock.
    public static func previewFrame(scene: CGImage, width: Int, height: Int, yaw: Double, clock: String) -> Data {
        let ctx = context(width, height)
        let w = CGFloat(width), h = CGFloat(height)
        let turn = yaw - yaw.rounded(.down)
        let x = -CGFloat(turn) * w
        ctx.draw(scene, in: CGRect(x: x, y: 0, width: w, height: h))
        ctx.draw(scene, in: CGRect(x: x + w, y: 0, width: w, height: h))
        let size = max(8, h / 16)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.6))
        ctx.fill(CGRect(x: size / 2, y: size / 2, width: textWidth(clock, size: size) + size, height: size * 1.6))
        drawText(ctx, clock, centerX: size + textWidth(clock, size: size) / 2, y: size, size: size,
                 color: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        return encode(ctx.makeImage()!, quality: 0.6)
    }

    public static func thumbnail(_ jpeg: Data, maxWidth: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxWidth,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return encode(img, quality: 0.7)
    }

    // MARK: - Helpers

    static func encode(_ image: CGImage, quality: Double) -> Data {
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return data as Data
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    private static func gradient(_ stops: [(CGFloat, CGFloat, CGFloat)]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                   colors: stops.map { CGColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) } as CFArray,
                   locations: nil)!
    }

    private static func line(_ text: String, size: CGFloat, color: CGColor) -> CTLine {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func textWidth(_ text: String, size: CGFloat) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, size: size, color: CGColor(gray: 1, alpha: 1)), nil, nil, nil))
    }

    private static func drawText(_ ctx: CGContext, _ text: String, centerX: CGFloat, y: CGFloat, size: CGFloat, color: CGColor) {
        let l = line(text, size: size, color: color)
        ctx.textPosition = CGPoint(x: centerX - textWidth(text, size: size) / 2, y: y)
        CTLineDraw(l, ctx)
    }
}
