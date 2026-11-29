import AppKit
import XCTest
@testable import PPPCompanionCore

final class DesignsTests: XCTestCase {
    func samplePhoto() -> CGImage {
        let w = 1200, h = 900
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (i, c) in [(0.95, 0.4, 0.3), (0.3, 0.7, 0.85), (0.4, 0.8, 0.45), (0.95, 0.8, 0.3)].enumerated() {
            ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
            ctx.fill(CGRect(x: 0, y: CGFloat(i) * CGFloat(h) / 4, width: CGFloat(w), height: CGFloat(h) / 4))
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        ctx.fillEllipse(in: CGRect(x: 480, y: 330, width: 240, height: 240))
        return ctx.makeImage()!
    }

    func save(_ cg: CGImage, _ name: String) {
        let rep = NSBitmapImageRep(cgImage: cg)
        let png = rep.representation(using: .png, properties: [:])!
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ppp-\(name).png")
        try? png.write(to: url)
    }

    func testRendersAllDesigns() {
        let photo = samplePhoto()
        let qr = Designs.qrSticker("https://github.com/jgm240/PPPCompanion", caption: "Scan me")
        let label = Designs.label("FRAGILE\nthis side up")
        var info = Designs.Card(name: "Ada Lovelace", title: "Software Engineer", handle: "@jgm240",
                                detail: "Berlin", url: "https://github.com/jgm240",
                                reposHeading: "Programmer of", repos: ["jgm240/PPPCompanion", "jgm240/cultivarOS", "torvalds/linux"])
        let card = Designs.businessCard(info)
        info.dark = true
        info.avatar = samplePhoto()
        save(Designs.businessCard(info), "card-dark")
        info.dark = false
        save(Designs.businessCard(info), "card-avatar")
        let pola = Designs.instantFilm(photo, caption: "summer '26")
        let film = Designs.film(photo)
        let monster = Designs.Monster(name: "Ember Fox", hp: 90, element: "Fire", image: photo, color: (0.90, 0.35, 0.22), pattern: .holo,
                                      abilities: [.init(name: "Ember Claw", damage: "30", text: "Flip a coin. If heads, the Defender is Burned."),
                                                  .init(name: "Inferno", damage: "80", text: "Discard a card.")],
                                      flavor: "Curls up in warm ashes.", rarity: 3)
        save(Designs.collectibleCard(monster), "monster")
        var plain = monster; plain.pattern = .stripes; plain.image = nil
        save(Designs.collectibleCard(plain), "monster-stripes")
        for (cg, want) in [(qr, (1000, 1180)), (label, (1500, 950)), (card, (1650, 1080))] {
            XCTAssertEqual([cg.width, cg.height], [want.0, want.1])
        }
        XCTAssertGreaterThan(pola.height, pola.width, "polaroid is portrait")
        XCTAssertGreaterThan(film.width, film.height, "film frame is landscape")
        for (cg, name) in [(qr, "qr"), (label, "label"), (card, "card"), (pola, "instantfilm"), (film, "film")] {
            save(cg, name)
        }
    }
}
