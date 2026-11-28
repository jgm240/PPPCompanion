// A command-line Bluetooth tool for the printer: connect, then either read status or run a full
// test print. For diagnostics only, on the user's own printer.
//   probe <address> <token-file> [channelID] [status|print]
// The token is read from a file (never passed on the command line) and never printed. Output goes
// to ~/Library/Logs/PPPCompanion/probe.log (and stderr).
import CoreGraphics
import Foundation
import IOBluetooth
import PPPCompanionCore

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PPPCompanion/probe.log")
try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? Data().write(to: logURL)
func say(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close() }
}
signal(SIGPIPE, SIG_IGN)

let args = CommandLine.arguments
guard args.count >= 3 else { say("usage: probe <address> <token-file> [channelID] [status|print]"); exit(2) }
let address = args[1]
let channelID = UInt8(args.count > 3 ? (Int(args[3]) ?? 1) : 1)
let mode = args.count > 4 ? args[4] : "status"

guard let tokenText = try? String(contentsOfFile: args[2], encoding: .utf8),
      let tokenBytes = try? parseToken(tokenText) else { say("bad or missing token file"); exit(2) }
let cipher = Cipher(key: tokenBytes)

final class Delegate: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var received = [UInt8]()
    var closed = false
    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length n: Int) {
        if let p, n > 0 { received.append(contentsOf: UnsafeRawBufferPointer(start: p, count: n)) }
    }
    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) { closed = true }
}

func hex(_ b: ArraySlice<UInt8>) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

/// A colourful test card: grayscale ramp, colour bands, and a full-bleed border.
func makeTestImage() -> CGImage {
    let w = PrinterSpec.width, h = PrinterSpec.height
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let bands: [(Double, Double, Double)] = [(0.90, 0.23, 0.21), (0.96, 0.58, 0.12), (0.96, 0.84, 0.22), (0.30, 0.73, 0.36), (0.20, 0.53, 0.86), (0.46, 0.30, 0.70)]
    let m = 70.0, bw = Double(w) - 2 * m
    let bottom = 200.0, top = Double(h) - 320
    let bh = (top - bottom) / Double(bands.count)
    for (i, c) in bands.enumerated() {
        ctx.setFillColor(CGColor(red: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fill(CGRect(x: m, y: bottom + Double(i) * bh + 8, width: bw, height: bh - 16))
    }
    let steps = 16
    for i in 0..<steps {
        let g = Double(i) / Double(steps - 1)
        ctx.setFillColor(CGColor(red: g, green: g, blue: g, alpha: 1))
        ctx.fill(CGRect(x: m + Double(i) * (bw / Double(steps)), y: Double(h) - 230, width: bw / Double(steps) + 1, height: 90))
    }
    ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.setLineWidth(8)
    ctx.stroke(CGRect(x: 24, y: 24, width: w - 48, height: h - 48))
    return ctx.makeImage()!
}

final class Printer {
    let channel: IOBluetoothRFCOMMChannel
    let del: Delegate
    var sn: UInt32 = 0
    init(_ channel: IOBluetoothRFCOMMChannel, _ del: Delegate) { self.channel = channel; self.del = del }

    func next() -> UInt32 { sn += 1; return sn }
    func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !del.closed { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
    }
    func sendFrame(_ bytes: [UInt8]) { var b = bytes; _ = channel.writeSync(&b, length: UInt16(b.count)) }

    @discardableResult
    func sendJSON(_ method: String, _ params: Any) -> Int {
        let id = Int(next())
        let d = try! JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params], options: [.sortedKeys])
        sendFrame(Frame(channel: Frame.json, interactive: Frame.request, encoding: Frame.encJSON, sn: UInt32(id), body: cipher.apply([UInt8](d))).bytes())
        return id
    }

    func call(_ method: String, _ params: Any, _ timeout: Double) -> [String: Any]? {
        let id = sendJSON(method, params)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            pump(0.25)
            for f in takeFrames(&del.received) where f.channel == Frame.json {
                let b = f.enctype != 0 ? cipher.apply(f.body) : f.body
                if let j = (try? JSONSerialization.jsonObject(with: Data(b))) as? [String: Any], (j["id"] as? NSNumber)?.intValue == id { return j }
            }
        }
        return nil
    }

    func status() {
        if let r = call("mixed_status", [], 10), let res = r["result"] as? [String: Any] {
            say("status: \(res["category"] ?? "?")/\(res["sub_category"] ?? "?"), battery \(res["battery"] ?? "?"), error \(res["error"] ?? "?")")
        } else {
            say("no status reply")
        }
    }

    /// Dump everything the printer tells us, including the full print_job reply (one attempt).
    func diag() {
        if let r = call("mixed_status", [], 10) { say("mixed_status (full): \(r)") } else { say("no mixed_status reply") }
        if let r = call("get_prop", ["device_info"], 10) { say("get_prop device_info: \(r)") }
        for prop in ["cap", "paper", "status", "error"] {
            if let r = call("get_prop", [prop], 8) { say("get_prop \(prop): \(r)") }
        }
        guard let jpeg = Layout.jpeg(makeTestImage()) else { say("no jpeg"); return }
        sendJSON("clean_data", ["delay_times": 0]); pump(0.6)
        let params: [String: Any] = ["copies": 1, "channel": 64, "job_type": 0, "file_size": jpeg.count]
        if let r = call("print_job", params, 30) { say("print_job reply (full): \(r)") } else { say("print_job: no reply") }
    }

    func printTestCard() {
        say("rendering test card…")
        guard let jpeg = Layout.jpeg(makeTestImage()) else { say("could not make the JPEG"); return }
        say("test JPEG: \(jpeg.count) bytes")
        sendJSON("clean_data", ["delay_times": 0]); pump(0.3)

        let params: [String: Any] = ["copies": 1, "channel": 64, "job_type": 0, "file_size": jpeg.count]
        var jobID: UInt32?
        let start = Date()
        while Date().timeIntervalSince(start) < 90 { // force: keep trying through busy
            guard let r = call("print_job", params, 30) else { say("print_job: no reply, retrying"); pump(1); continue }
            if let e = r["error"] as? [String: Any] {
                say("print_job error \(e["code"] ?? "?") — forcing, resending clean_data")
                sendJSON("clean_data", ["delay_times": 0]); pump(0.5); continue
            }
            if let jid = ((r["result"] as? [String: Any])?["job_id"] as? NSNumber)?.uint32Value { jobID = jid; break }
            say("print_job unexpected reply: \(r)"); pump(1)
        }
        guard let jobID else { say("could not start a job after 90s (printer stayed busy)"); return }
        say("job \(jobID): sending the photo…")

        let chunk = PrinterSpec.chunk, total = max(1, (jpeg.count + chunk - 1) / chunk)
        let jobLE = withUnsafeBytes(of: jobID.littleEndian) { Array($0) }
        for i in 0..<total {
            let piece = Array(jpeg[(i * chunk)..<min(jpeg.count, (i + 1) * chunk)])
            sendFrame(Frame(channel: Frame.file, interactive: Frame.request, encoding: Frame.encHex, sn: next(),
                            total: UInt16(total), num: UInt16(i + 1), body: cipher.apply(jobLE + piece)).bytes())
            pump(0.03)
            if i % 10 == 0 || i + 1 == total { say("sent chunk \(i + 1)/\(total)") }
        }

        if let r = call("confirm_job", [Int(jobID)], 15), (r["result"] as? [Any])?.first as? String == "OK" {
            say("confirm_job: OK — the printer is printing")
        } else { say("confirm_job was not accepted"); return }

        let end = Date().addingTimeInterval(180)
        while Date() < end {
            pump(1.5)
            if let r = call("job_info", [Int(jobID)], 10), let d = (r["result"] as? [Any])?.first as? [String: Any] {
                let state = d["job_state"] as? String ?? "?"
                say("job_state: \(state)")
                if state == "finished" { say("PRINTED ✓ — the test card is done"); return }
            }
            status()
        }
        say("timed out waiting for the print to finish")
    }
}

guard let device = IOBluetoothDevice(addressString: address) else { say("no such device"); exit(1) }
say("device: \(device.name ?? "?")  paired: \(device.isPaired())  mode: \(mode)")
let baseband = device.openConnection()
say("baseband openConnection: \(baseband == kIOReturnSuccess ? "ok" : "IOReturn \(baseband)")")

let del = Delegate()
var channel: IOBluetoothRFCOMMChannel?
var open = kIOReturnError
for attempt in 1...4 {
    open = device.openRFCOMMChannelSync(&channel, withChannelID: channelID, delegate: del)
    if open == kIOReturnSuccess { break }
    say("open channel \(channelID) attempt \(attempt): IOReturn \(open) — retrying")
    Thread.sleep(forTimeInterval: 1.5)
}
guard open == kIOReturnSuccess, let channel else { say("open channel \(channelID): FAILED (IOReturn \(open))"); exit(1) }
say("open channel \(channelID): ok, MTU \(channel.getMTU())")

let printer = Printer(channel, del)
switch mode {
case "print": printer.printTestCard()
case "diag": printer.diag()
default: printer.status()
}

channel.close()
device.closeConnection()
say("done.")
exit(0)
