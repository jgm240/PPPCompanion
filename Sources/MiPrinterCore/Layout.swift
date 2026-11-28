// Laying a photo out on the 2x3" paper and making the JPEG the printer wants.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PhotoFit: String, CaseIterable, Identifiable, Sendable {
    /// Fill the paper, cutting off what sticks out.
    case fill
    /// Show the whole photo, with white bands.
    case whole

    public var id: String { rawValue }
    public var label: String { self == .fill ? "Fill" : "Whole photo" }
}

public enum Layout {
    /// Quarter turns (clockwise) that make a landscape photo stand up on the portrait paper.
    public static func autoTurns(for image: CGImage) -> Int {
        image.width > image.height ? 1 : 0
    }

    /// The photo drawn on white paper of `width` x `height`, turned `turns` quarter turns clockwise.
    public static func render(_ image: CGImage, turns: Int, fit: PhotoFit, width: Int = PrinterSpec.width, height: Int = PrinterSpec.height) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high

        let q = ((turns % 4) + 4) % 4
        let (iw, ih) = (Double(image.width), Double(image.height))
        // size of the photo once turned
        let (tw, th) = q % 2 == 1 ? (ih, iw) : (iw, ih)
        let (W, H) = (Double(width), Double(height))
        let k = fit == .fill ? max(W / tw, H / th) : min(W / tw, H / th)

        // CoreGraphics' y axis points up, so a clockwise turn on screen is a negative angle here
        ctx.translateBy(x: W / 2, y: H / 2)
        ctx.rotate(by: -Double(q) * .pi / 2)
        ctx.scaleBy(x: k, y: k)
        ctx.draw(image, in: CGRect(x: -iw / 2, y: -ih / 2, width: iw, height: ih))
        return ctx.makeImage()
    }

    /// A baseline JPEG of `image`.
    public static func jpeg(_ image: CGImage, quality: Double = 0.9) -> [UInt8]? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return [UInt8](data as Data)
    }

    /// The bytes to send for this photo.
    public static func printJPEG(_ image: CGImage, turns: Int, fit: PhotoFit) -> [UInt8]? {
        render(image, turns: turns, fit: fit).flatMap { jpeg($0) }
    }

    /// Load a photo from disk, applying its EXIF orientation, at most `maxSide` pixels on a side.
    public static func load(_ url: URL, maxSide: Int = 2400) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
