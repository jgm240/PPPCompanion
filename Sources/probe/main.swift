// A command-line Bluetooth probe: connect to the printer, send one status request, and dump what
// comes back. For diagnosing why the printer accepts the socket but gives no readable reply.
//   probe <address> <token-file> [channelID] [method]
// The token is read from a file (not passed on the command line) and never printed. Output goes to
// both stdout and ~/Library/Logs/MiPrinter/probe.log, so it is readable when launched as a bundle.
// Run only for the user's own printer.
import Foundation
import IOBluetooth
import MiPrinterCore

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MiPrinter/probe.log")
try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? Data().write(to: logURL)
func say(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data((s + "\n").utf8)); try? h.close() }
}
signal(SIGPIPE, SIG_IGN)

let args = CommandLine.arguments
guard args.count >= 3 else { say("usage: probe <address> <token-file> [channelID] [method]"); exit(2) }
let address = args[1]
let channelID = UInt8(args.count > 3 ? (Int(args[3]) ?? 1) : 1)
let method = args.count > 4 ? args[4] : "mixed_status"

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

guard let device = IOBluetoothDevice(addressString: address) else { say("no such device"); exit(1) }
say("device: \(device.name ?? "?")  paired: \(device.isPaired())")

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
say("building \(method) request…")

var body = Array("{\"id\":1,\"method\":\"\(method)\",\"params\":[]}".utf8)
body = cipher.apply(body)
var frame = Frame(channel: Frame.json, interactive: Frame.request, encoding: Frame.encJSON, sn: 1, body: body).bytes()
say("frame built (\(frame.count) bytes); writing…")
let wrote = channel.writeSync(&frame, length: UInt16(frame.count))
say("sent \(method) request: \(wrote == kIOReturnSuccess ? "ok" : "write FAILED (\(wrote))")")

let deadline = Date().addingTimeInterval(8)
while Date() < deadline && !del.closed {
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.25))
}
channel.close()
device.closeConnection()

say("---")
say("received \(del.received.count) bytes\(del.closed ? " (printer closed the link)" : "")")
if !del.received.isEmpty { say("raw head: \(hex(del.received.prefix(56)))") }

var buf = del.received
let frames = takeFrames(&buf)
say("parsed \(frames.count) frame(s), \(buf.count) byte(s) left over")
for (i, f) in frames.enumerated() {
    let b = f.enctype != 0 ? cipher.apply(f.body) : f.body
    let json = (try? JSONSerialization.jsonObject(with: Data(b))) as? [String: Any]
    say("frame \(i): channel \(f.channel), interactive \(f.interactive), encoding \(f.encoding), enctype \(f.enctype), body \(f.body.count) bytes, decryptsToJSON \(json != nil)")
    if let json { say("  JSON: \(json)") } else { say("  decrypted head: \(hex(b.prefix(32)))") }
}
exit(0)
