import CoreGraphics
import XCTest
@testable import PPPCompanionCore

final class ProtocolTests: XCTestCase {
    let token = try! parseToken("00112233445566778899aabb")

    func quick(_ c: PrinterClient) -> PrinterClient {
        c.pauseClean = 0
        c.pauseChunk = 0
        c.pausePoll = 0
        c.replyWait = 0.2
        return c
    }

    func testRC4MatchesTheKnownVector() {
        let c = Cipher(key: Array("Key".utf8))
        let enc = c.apply(Array("Plaintext".utf8))
        XCTAssertEqual(enc, [0xBB, 0xF3, 0x16, 0xE8, 0xD9, 0x40, 0xAF, 0x0A, 0xD3])
        XCTAssertEqual(c.apply(enc), Array("Plaintext".utf8), "the stream restarts for each body")
    }

    func testAddressesAndTokens() throws {
        XCTAssertEqual(try parseAddress("F0:13:c1:3F:63:94"), [0xF0, 0x13, 0xC1, 0x3F, 0x63, 0x94])
        XCTAssertEqual(try parseAddress("f0-13-c1-3f-63-94")[5], 0x94)
        XCTAssertThrowsError(try parseAddress("F0:13:C1"))
        XCTAssertThrowsError(try parseAddress("zz:13:c1:3f:63:94"))
        XCTAssertEqual(token.count, 12)
        XCTAssertEqual(try parseToken(" 0011 2233 4455 6677 8899 aabb ")[11], 0xBB)
        XCTAssertThrowsError(try parseToken("abc"))
        XCTAssertThrowsError(try parseToken("0011223344556677889900gg"))
    }

    func testFramesRoundTripAndSurviveNoise() {
        let f = Frame(channel: 1, interactive: 6, encoding: 3, sn: 7, body: Array("{\"id\":7}".utf8))
        let b = f.bytes()
        XCTAssertEqual(b.count, 30)
        XCTAssertEqual(Array(b[0..<6]), [0x7E, 0x64, 0, 1, 6, 3])
        XCTAssertEqual(UInt16(b[18]) | UInt16(b[19]) << 8, 8 | 4 << 10)
        XCTAssertEqual(b[28], UInt8(truncatingIfNeeded: b[0..<28].reduce(0) { $0 + UInt32($1) } - 126))
        var many = f
        many.total = 3
        XCTAssertEqual(many.bytes()[19] & 0x20, 0x20, "multi-package bit")

        var bad = b
        bad[25] ^= 1 // broken checksum: skipped
        var buf: [UInt8] = [0x7E, 9, 9] + b + bad + Array(b[0..<10])
        XCTAssertEqual(takeFrames(&buf), [f])
        buf += b[10...]
        XCTAssertEqual(takeFrames(&buf), [f], "the split frame is found after the broken one")
        XCTAssertTrue(buf.isEmpty)
    }

    func testParsesReplyWithThePrintersVersionByte() {
        // the real printer replies with version byte 0x01, not the 0x64 we send
        var b = Frame(channel: 1, interactive: 6, encoding: 3, sn: 0, body: Array("{\"id\":1,\"result\":{}}".utf8)).bytes()
        b[1] = 0x01
        b[b.count - 2] = checksum(b[0..<(b.count - 2)]) // recompute over the changed header
        var buf = b
        let frames = takeFrames(&buf)
        XCTAssertEqual(frames.count, 1, "a reply with version 0x01 must still parse")
        XCTAssertEqual(frames.first?.channel, 1)
        XCTAssertTrue(buf.isEmpty)
    }

    func testReadsStatusAndInfo() async throws {
        let fake = FakePrinter(token: token)
        let c = quick(PrinterClient(link: fake, token: token))
        let s = try await c.status()
        XCTAssertEqual(s, PrinterStatus(battery: 73, category: "idle", phase: "idle", error: "0"))
        XCTAssertNil(s.problem)
        try await c.stayAwake()
        let info = try await c.deviceInfo()
        XCTAssertEqual(info["fw_ver"], "1.0.3")
        do {
            _ = try await c.call("nope", [])
            XCTFail("unknown method")
        } catch {
            XCTAssertEqual(error as? PrinterError, .code(-1, "unknown"))
        }
        XCTAssertEqual(fake.calls, ["mixed_status", "retime", "get_prop", "nope"])
    }

    func testAWrongTokenGetsNoAnswer() async {
        let c = quick(PrinterClient(link: FakePrinter(token: token), token: try! parseToken("ffffffffffffffffffffffff")))
        do {
            _ = try await c.status()
            XCTFail("should time out")
        } catch {
            XCTAssertEqual(error as? PrinterError, .noAnswer)
        }
    }

    func testPrintsAPhotoInChunks() async throws {
        let fake = FakePrinter(token: token)
        fake.busyAnswers = 1
        let c = quick(PrinterClient(link: fake, token: token))
        let jpeg = (0..<(PrinterSpec.chunk * 2 + 100)).map { UInt8($0 % 251) }
        var steps = [PrintProgress]()
        try await c.print(jpeg: jpeg, copies: 2) { steps.append($0) }
        XCTAssertEqual(fake.received, jpeg)
        XCTAssertEqual(fake.fileFrames.map { [$0.num, $0.total] }, [[1, 3], [2, 3], [3, 3]])
        XCTAssertEqual(Array(fake.calls.prefix(3)), ["clean_data", "print_job", "print_job"], "busy, then accepted")
        XCTAssertTrue(fake.calls.contains("confirm_job"))
        XCTAssertTrue(steps.contains { $0.text == "The printer is busy, waiting" })
        XCTAssertTrue(steps.contains { $0.text == "Printing" })
        XCTAssertEqual(steps.last, PrintProgress("Printed", 1))
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $0.fraction <= $1.fraction }, "progress only goes forward")
    }
}

final class LayoutTests: XCTestCase {
    /// 40 x 20, left half red, right half blue.
    func wideImage() -> CGImage {
        let ctx = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
        return ctx.makeImage()!
    }

    /// (r, g, b) at (x, y), counted from the top left as on screen.
    func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        let i = (y * img.width + x) * 4 // the bitmap's first row is the top row
        return [px[i], px[i + 1], px[i + 2]]
    }

    /// "red", "blue" or "white", ignoring small colour-management shifts.
    func colour(_ img: CGImage, _ x: Int, _ y: Int) -> String {
        let p = pixel(img, x, y)
        if p.allSatisfy({ $0 > 230 }) { return "white" }
        if p[0] > 200 && p[2] < 60 { return "red" }
        if p[2] > 200 && p[0] < 60 { return "blue" }
        return "\(p)"
    }

    func testLaysPhotosOutOnThePaper() {
        let src = wideImage()
        XCTAssertEqual(Layout.autoTurns(for: src), 1)
        // turned a quarter clockwise, the red (left) half ends up on top
        let up = Layout.render(src, turns: 1, fit: .fill, width: 20, height: 30)!
        XCTAssertEqual(colour(up, 10, 3), "red")
        XCTAssertEqual(colour(up, 10, 26), "blue")
        // not turned and shown whole: white bands above and below
        let whole = Layout.render(src, turns: 0, fit: .whole, width: 20, height: 30)!
        XCTAssertEqual(colour(whole, 10, 1), "white")
        XCTAssertEqual(colour(whole, 2, 15), "red")
        XCTAssertEqual(colour(whole, 18, 15), "blue")
        // filled: nothing white is left
        let fill = Layout.render(src, turns: 0, fit: .fill, width: 20, height: 30)!
        for (x, y) in [(0, 0), (19, 0), (0, 29), (19, 29), (10, 15)] {
            XCTAssertNotEqual(colour(fill, x, y), "white")
        }
    }

    func testMakesAPrinterSizedBaselineJPEG() throws {
        let j = try XCTUnwrap(Layout.printJPEG(wideImage(), turns: 1, fit: .fill))
        XCTAssertEqual(Array(j.prefix(2)), [0xFF, 0xD8])
        let sof = try XCTUnwrap((0..<(j.count - 9)).first { j[$0] == 0xFF && j[$0 + 1] == 0xC0 }, "baseline SOF0")
        XCTAssertEqual(Int(j[sof + 5]) << 8 | Int(j[sof + 6]), PrinterSpec.height)
        XCTAssertEqual(Int(j[sof + 7]) << 8 | Int(j[sof + 8]), PrinterSpec.width)
        XCTAssertFalse((0..<(j.count - 1)).contains { j[$0] == 0xFF && j[$0 + 1] == 0xC2 }, "not progressive")
    }
}
