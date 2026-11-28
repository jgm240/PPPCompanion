// The wire format of the Xiaomi Mi Portable Photo Printer (Hannto "basil", ZINK 2x3").
//
// Bluetooth Classic RFCOMM channel 1. Each frame carries an RC4-encrypted JSON-RPC message or a
// piece of the JPEG. The RC4 key is the printer's own 12-byte token from Mi Home.
// Based on the notes in the MIT-licensed github.com/fliptheweb/mi-portable-photo-printer;
// this is a fresh implementation. Xiaomi and Hannto are trademarks of their owners.
import Foundation

public enum PrinterSpec {
    /// The paper in pixels, portrait.
    public static let width = 1040
    public static let height = 1560
    public static let rfcommChannel: UInt8 = 1
    /// JPEG bytes per file frame (the 4-byte job id brings the body to 928).
    public static let chunk = 924
    public static let busyCode = -8006
}

public enum InputError: LocalizedError, Equatable {
    case badAddress
    case badToken

    public var errorDescription: String? {
        switch self {
        case .badAddress: return "A Bluetooth address looks like AA:BB:CC:DD:EE:FF."
        case .badToken: return "The token is 24 hex characters (0–9, a–f)."
        }
    }
}

/// "AA:BB:CC:DD:EE:FF" (or with dashes) to six bytes, most significant first.
public func parseAddress(_ s: String) throws -> [UInt8] {
    let parts = s.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == ":" || $0 == "-" })
    guard parts.count == 6 else { throw InputError.badAddress }
    return try parts.map { p in
        guard p.count == 2, let b = UInt8(p, radix: 16) else { throw InputError.badAddress }
        return b
    }
}

/// The token's hex (24 characters for this printer; spaces are ignored).
public func parseToken(_ s: String) throws -> [UInt8] {
    let t = s.filter { !$0.isWhitespace }
    guard t.count >= 16, t.count <= 64, t.count % 2 == 0, t.allSatisfy(\.isHexDigit) else { throw InputError.badToken }
    let chars = Array(t)
    return stride(from: 0, to: chars.count, by: 2).map { UInt8(String(chars[$0...$0 + 1]), radix: 16)! }
}

/// Plain RC4 (also used, with the first 1024 bytes dropped, by the Xiaomi cloud).
public struct RC4: Sendable {
    var s: [UInt8]
    var i: UInt8 = 0
    var j: UInt8 = 0

    public init(key: [UInt8], drop: Int = 0) {
        precondition(!key.isEmpty)
        s = (0...255).map { UInt8($0) }
        var j: UInt8 = 0
        for i in 0..<256 {
            j = j &+ s[i] &+ key[i % key.count]
            s.swapAt(i, Int(j))
        }
        for _ in 0..<drop { _ = next() }
    }

    public mutating func next() -> UInt8 {
        i = i &+ 1
        j = j &+ s[Int(i)]
        s.swapAt(Int(i), Int(j))
        return s[Int(s[Int(i)] &+ s[Int(j)])]
    }

    public mutating func apply(_ data: [UInt8]) -> [UInt8] {
        data.map { $0 ^ next() }
    }
}

/// RC4 keyed with the token. The printer restarts the stream for every frame, so one precomputed
/// keystream XORs every body from its start.
public struct Cipher: Sendable {
    let keystream: [UInt8]

    public init(key: [UInt8], length: Int = 1024) {
        var rc4 = RC4(key: key)
        keystream = (0..<length).map { _ in rc4.next() }
    }

    public func apply(_ data: [UInt8]) -> [UInt8] {
        var out = data
        for k in 0..<min(out.count, keystream.count) { out[k] ^= keystream[k] }
        return out
    }
}

public struct Frame: Equatable, Sendable {
    public static let json: UInt8 = 1
    public static let file: UInt8 = 2
    public static let request: UInt8 = 6
    public static let response: UInt8 = 7
    public static let encHex: UInt8 = 2
    public static let encJSON: UInt8 = 3
    public static let rc4: UInt16 = 4

    public var channel: UInt8
    public var interactive: UInt8
    public var encoding: UInt8
    public var sn: UInt32
    public var total: UInt16 = 1
    public var num: UInt16 = 1
    public var enctype: UInt16 = Frame.rc4
    /// Still encrypted when `enctype` is not 0.
    public var body: [UInt8]

    public init(channel: UInt8, interactive: UInt8, encoding: UInt8, sn: UInt32, total: UInt16 = 1, num: UInt16 = 1, enctype: UInt16 = Frame.rc4, body: [UInt8]) {
        self.channel = channel
        self.interactive = interactive
        self.encoding = encoding
        self.sn = sn
        self.total = total
        self.num = num
        self.enctype = enctype
        self.body = body
    }

    /// 7E 64 00, channel, interactive, encoding, arc sn (u32), sn (u32), package total and number
    /// (u16), attribute (length | enctype << 10 | multi-package bit), body, checksum, 7E.
    /// Little endian throughout.
    public func bytes() -> [UInt8] {
        precondition(body.count < 1024, "a frame body is at most 1023 bytes")
        var b: [UInt8] = [0x7E, 0x64, 0, channel, interactive, encoding, 0, 0, 0, 0]
        b += le(sn) + le(total) + le(num)
        let attr = UInt16(body.count) | (enctype << 10) | (total > 1 ? 0x2000 : 0)
        b += le(attr)
        b += body
        b.append(checksum(b[...]))
        b.append(0x7E)
        return b
    }
}

func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] {
    withUnsafeBytes(of: v.littleEndian) { Array($0) }
}

func checksum(_ headAndBody: ArraySlice<UInt8>) -> UInt8 {
    UInt8(truncatingIfNeeded: headAndBody.reduce(0) { $0 &+ UInt32($1) } &- 126)
}

/// Takes every complete frame off the front of `buf`, skipping noise; a partial frame stays.
public func takeFrames(_ buf: inout [UInt8]) -> [Frame] {
    var out = [Frame]()
    var i = 0
    while i < buf.count {
        guard buf[i] == 0x7E else { i += 1; continue }
        // Byte 1 is a version that differs between the app (0x64) and the printer's replies (0x01),
        // so do not gate on it; byte 2 is always reserved 0. The checksum and tail below are what
        // actually confirm a frame, so a stray 0x7E in noise is rejected there.
        if i + 2 < buf.count && buf[i + 2] != 0 {
            i += 1
            continue
        }
        if buf.count - i < 22 { break }
        let attr = UInt16(buf[i + 18]) | UInt16(buf[i + 19]) << 8
        let n = Int(attr & 0x3FF)
        if buf.count - i < 22 + n { break }
        let f = buf[i..<(i + 22 + n)]
        let s = f.startIndex
        guard f[s + 21 + n] == 0x7E, f[s + 20 + n] == checksum(f[s..<(s + 20 + n)]) else { i += 1; continue }
        let u32 = { (o: Int) in UInt32(f[s + o]) | UInt32(f[s + o + 1]) << 8 | UInt32(f[s + o + 2]) << 16 | UInt32(f[s + o + 3]) << 24 }
        let u16 = { (o: Int) in UInt16(f[s + o]) | UInt16(f[s + o + 1]) << 8 }
        out.append(Frame(channel: f[s + 3], interactive: f[s + 4], encoding: f[s + 5], sn: u32(10), total: u16(14), num: u16(16),
                         enctype: (attr >> 10) & 7, body: Array(f[(s + 20)..<(s + 20 + n)])))
        i += 22 + n
    }
    buf.removeFirst(i)
    return out
}
