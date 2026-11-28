// Things you can print besides a plain photo: QR stickers, text labels, business cards, and photo
// frames (instant film, film strip). Each returns a CGImage that the normal print path lays out on the paper.
import AppKit
import CoreImage.CIFilterBuiltins
import Foundation

public enum Designs {
    // Warm paper-friendly palette (ZINK has no white ink, so "white" is unprinted paper).
    static let ink = NSColor(calibratedWhite: 0.08, alpha: 1)
    static let paper = NSColor.white

    /// Draw into a bitmap with a top-left origin (flipped), returning a CGImage.
    static func image(_ w: Int, _ h: Int, background: NSColor = .white, _ draw: (CGSize) -> Void) -> CGImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let base = NSGraphicsContext(bitmapImageRep: rep)!
        let cg = base.cgContext
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: 1, y: -1)
        let flipped = NSGraphicsContext(cgContext: cg, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flipped
        background.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: w, height: h)).fill()
        draw(CGSize(width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    static func text(_ s: String, in rect: NSRect, font: NSFont, color: NSColor = ink, align: NSTextAlignment = .center, wrap: Bool = true) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]).draw(in: rect)
    }

    /// Largest point size at which `s` fits in `width` on one line, capped at `max`.
    static func fitFont(_ s: String, width: CGFloat, max: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        var size = max
        while size > 8 {
            let f = NSFont.systemFont(ofSize: size, weight: weight)
            if (s as NSString).size(withAttributes: [.font: f]).width <= width { return f }
            size -= 2
        }
        return NSFont.systemFont(ofSize: 8, weight: weight)
    }

    /// A QR code as an NSImage (crisp, no interpolation when drawn).
    public static func qrImage(_ text: String, correction: String = "M") -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = correction
        guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 16, y: 16)) else { return nil }
        let rep = NSCIImageRep(ciImage: ci)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    static func drawQR(_ text: String, in rect: NSRect) {
        guard let qr = qrImage(text) else { return }
        NSGraphicsContext.current?.imageInterpolation = .none
        qr.draw(in: rect)
        NSGraphicsContext.current?.imageInterpolation = .default
    }

    // MARK: QR sticker

    /// A QR code sticker with an optional caption underneath.
    public static func qrSticker(_ text: String, caption: String = "") -> CGImage {
        let (w, h) = (1000, caption.isEmpty ? 1000 : 1180)
        return image(w, h) { _ in
            let m: CGFloat = 90
            drawQR(text, in: NSRect(x: m, y: m, width: CGFloat(w) - 2 * m, height: CGFloat(w) - 2 * m))
            if !caption.isEmpty {
                self.text(caption, in: NSRect(x: 40, y: CGFloat(w) - 20, width: CGFloat(w) - 80, height: 180),
                          font: fitFont(caption, width: CGFloat(w) - 120, max: 90, weight: .semibold))
            }
        }
    }

    // MARK: label

    /// A text label (landscape), optionally boxed.
    public static func label(_ body: String, boxed: Bool = true) -> CGImage {
        let (w, h) = (1500, 950)
        return image(w, h) { size in
            if boxed {
                ink.setStroke()
                let b = NSBezierPath(roundedRect: NSRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80), xRadius: 40, yRadius: 40)
                b.lineWidth = 14
                b.stroke()
            }
            let inset: CGFloat = boxed ? 110 : 70
            let area = NSRect(x: inset, y: inset, width: size.width - 2 * inset, height: size.height - 2 * inset)
            // size the text to roughly fill the area (wrap-aware, shrink until it fits the height)
            var pt: CGFloat = 320
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            while pt > 20 {
                let f = NSFont.systemFont(ofSize: pt, weight: .bold)
                let bounds = (body as NSString).boundingRect(with: NSSize(width: area.width, height: .greatestFiniteMagnitude),
                                                             options: [.usesLineFragmentOrigin], attributes: [.font: f, .paragraphStyle: p])
                if bounds.height <= area.height { break }
                pt -= 10
            }
            let f = NSFont.systemFont(ofSize: pt, weight: .bold)
            let th = (body as NSString).boundingRect(with: NSSize(width: area.width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin], attributes: [.font: f, .paragraphStyle: p]).height
            text(body, in: NSRect(x: area.minX, y: area.midY - th / 2, width: area.width, height: th), font: f)
        }
    }

    // MARK: business card

    public struct Card: Sendable {
        public var name: String
        public var title: String
        public var handle: String
        public var detail: String
        public var url: String
        /// A "Programmer of" / "Contributor to" section heading.
        public var reposHeading: String
        /// Repositories to list (e.g. "jgm240/PPPCompanion").
        public var repos: [String]
        /// The profile picture, or a custom one the user chose.
        public var avatar: CGImage?
        public var dark: Bool
        public var accent: (r: Double, g: Double, b: Double)

        public init(name: String, title: String = "", handle: String = "", detail: String = "", url: String = "",
                    reposHeading: String = "Contributor to", repos: [String] = [], avatar: CGImage? = nil,
                    dark: Bool = false, accent: (r: Double, g: Double, b: Double) = (0.20, 0.53, 0.86)) {
            self.name = name; self.title = title; self.handle = handle; self.detail = detail; self.url = url
            self.reposHeading = reposHeading; self.repos = repos; self.avatar = avatar; self.dark = dark; self.accent = accent
        }
    }

    /// A business card (landscape, ~3:2). QR links to `url`; avatar shown if present; lists repos
    /// under a "Programmer of" / "Contributor to" heading.
    public static func businessCard(_ c: Card) -> CGImage {
        let (w, h) = (1650, 1080)
        let accent = NSColor(calibratedRed: c.accent.r, green: c.accent.g, blue: c.accent.b, alpha: 1)
        let bg = c.dark ? NSColor(calibratedWhite: 0.11, alpha: 1) : NSColor.white
        let fg = c.dark ? NSColor(calibratedWhite: 0.97, alpha: 1) : ink
        return image(w, h, background: bg) { size in
            accent.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 36, height: size.height)).fill()

            // avatar, top-right (so it never pushes the text down)
            if let a = c.avatar {
                let d: CGFloat = 220
                let r = NSRect(x: size.width - d - 100, y: 90, width: d, height: d)
                let clip = NSBezierPath(ovalIn: r)
                NSGraphicsContext.current?.saveGraphicsState()
                clip.addClip()
                NSImage(cgImage: a, size: r.size).draw(in: r)
                NSGraphicsContext.current?.restoreGraphicsState()
                accent.setStroke(); clip.lineWidth = 8; clip.stroke()
            }

            let left: CGFloat = 110
            let colW: CGFloat = 900
            var y: CGFloat = 110
            text(c.name, in: NSRect(x: left, y: y, width: colW, height: 140),
                 font: fitFont(c.name, width: colW, max: 120, weight: .bold), color: fg, align: .left, wrap: false)
            y += 132
            if !c.title.isEmpty {
                text(c.title, in: NSRect(x: left, y: y, width: colW, height: 80),
                     font: fitFont(c.title, width: colW, max: 60, weight: .regular), color: accent, align: .left, wrap: false)
                y += 78
            }
            for line in [c.handle, c.detail].filter({ !$0.isEmpty }) {
                text(line, in: NSRect(x: left, y: y, width: colW, height: 64),
                     font: fitFont(line, width: colW, max: 46, weight: .regular), color: fg.withAlphaComponent(0.7), align: .left, wrap: false)
                y += 62
            }
            if !c.repos.isEmpty {
                y += 26
                text(c.reposHeading.uppercased(), in: NSRect(x: left, y: y, width: colW, height: 46),
                     font: NSFont.systemFont(ofSize: 34, weight: .heavy), color: accent, align: .left, wrap: false)
                y += 54
                for repo in c.repos.prefix(4) {
                    accent.withAlphaComponent(0.9).setFill()
                    NSBezierPath(ovalIn: NSRect(x: left + 4, y: y + 16, width: 16, height: 16)).fill()
                    text(repo, in: NSRect(x: left + 42, y: y, width: colW - 42, height: 58),
                         font: NSFont.monospacedSystemFont(ofSize: 42, weight: .medium), color: fg, align: .left, wrap: false)
                    y += 60
                }
            }
            if !c.url.isEmpty {
                let d: CGFloat = 300
                let panel = NSRect(x: size.width - d - 110, y: size.height - d - 110, width: d, height: d).insetBy(dx: -28, dy: -28)
                // a white panel so the QR scans on dark cards too
                NSColor.white.setFill()
                NSBezierPath(roundedRect: panel, xRadius: 24, yRadius: 24).fill()
                drawQR(c.url, in: NSRect(x: size.width - d - 110, y: size.height - d - 110, width: d, height: d))
            }
        }
    }

    // MARK: photo frames

    /// A white instant-film frame with a wide bottom margin and an optional caption.
    public static func instantFilm(_ photo: CGImage, caption: String = "") -> CGImage {
        let inner: CGFloat = 820
        let border: CGFloat = 60
        let bottom: CGFloat = caption.isEmpty ? 150 : 260
        let (w, h) = (inner + 2 * border, inner + border + bottom)
        return image(Int(w), Int(h), background: .white) { _ in
            // soft drop shadow then the photo, cover-cropped into the window
            let win = NSRect(x: border, y: border, width: inner, height: inner)
            NSColor(white: 0, alpha: 0.12).setFill()
            NSBezierPath(rect: win.insetBy(dx: -4, dy: -4)).fill()
            drawAspectFill(photo, in: win)
            if !caption.isEmpty {
                let f = NSFont(name: "Bradley Hand", size: 92) ?? NSFont.systemFont(ofSize: 86, weight: .medium)
                text(caption, in: NSRect(x: border, y: inner + border + 20, width: inner, height: bottom - 40),
                     font: f, color: ink, wrap: false)
            }
        }
    }

    /// A 35mm-film look: black frame, photo in the window, sprocket holes top and bottom.
    public static func film(_ photo: CGImage, frameNo: String = "22A") -> CGImage {
        let (w, h) = (1500, 1040)
        let bar: CGFloat = 150 // black top/bottom bars with holes
        return image(w, h, background: NSColor(white: 0.06, alpha: 1)) { size in
            let win = NSRect(x: 70, y: bar, width: size.width - 140, height: size.height - 2 * bar)
            drawAspectFill(photo, in: win)
            // sprocket holes
            NSColor.white.setFill()
            let hole = NSSize(width: 54, height: 78)
            let gap: CGFloat = 96
            var x: CGFloat = 60
            while x + hole.width < size.width - 40 {
                for cy in [bar / 2, size.height - bar / 2] {
                    NSBezierPath(roundedRect: NSRect(x: x, y: cy - hole.height / 2, width: hole.width, height: hole.height), xRadius: 12, yRadius: 12).fill()
                }
                x += hole.width + gap
            }
            // frame markings
            let f = NSFont.monospacedSystemFont(ofSize: 40, weight: .bold)
            text(frameNo + " ▸", in: NSRect(x: size.width - 300, y: bar + 12, width: 260, height: 50), font: f, color: NSColor(calibratedRed: 1, green: 0.75, blue: 0.1, alpha: 1), align: .right, wrap: false)
            text("FILM 400", in: NSRect(x: 80, y: size.height - bar - 60, width: 300, height: 50), font: f, color: NSColor(white: 1, alpha: 0.85), align: .left, wrap: false)
        }
    }

    /// Draw `photo` filling `rect` (centre-cropped to cover).
    static func drawAspectFill(_ photo: CGImage, in rect: NSRect) {
        let (iw, ih) = (CGFloat(photo.width), CGFloat(photo.height))
        let scale = Swift.max(rect.width / iw, rect.height / ih)
        let (dw, dh) = (iw * scale, ih * scale)
        let src = NSRect(x: (dw - rect.width) / 2 / scale, y: (dh - rect.height) / 2 / scale, width: rect.width / scale, height: rect.height / scale)
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        let img = NSImage(cgImage: photo, size: NSSize(width: iw, height: ih))
        img.draw(in: rect, from: src, operation: .copy, fraction: 1)
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}
