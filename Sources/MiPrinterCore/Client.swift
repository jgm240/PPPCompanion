// JSON-RPC over the printer's frames: status, keep-awake and the print job.
import Foundation

/// A byte pipe to the printer.
public protocol PrinterLink: AnyObject {
    func send(_ bytes: [UInt8]) async throws
    /// What has arrived, waiting at most `timeout` seconds for the first bytes; empty if nothing came.
    func receive(timeout: TimeInterval) async throws -> [UInt8]
}

public struct PrinterStatus: Equatable, Sendable {
    /// Percent, when the printer said.
    public var battery: Int?
    /// "idle" between jobs, "processing" while printing.
    public var category: String
    /// Where a job is: init, smart_sheet, decoding, pre_heat, load_paper, printing, idle.
    public var phase: String
    /// The printer's own error field ("" or "0" when all is well).
    public var error: String

    public init(battery: Int?, category: String, phase: String, error: String) {
        self.battery = battery
        self.category = category
        self.phase = phase
        self.error = error
    }

    init(json: [String: Any]) {
        battery = (json["battery"] as? NSNumber)?.intValue
        category = text(json["category"])
        phase = text(json["sub_category"])
        error = text(json["error"])
    }

    public var isPrinting: Bool { category == "processing" }

    public var problem: String? {
        switch error {
        case "", "0", "none", "null": return nil
        default: return "The printer reports error \(error)."
        }
    }

    /// Ready to accept a print: between jobs and past the "init" startup sub-state.
    public var readyToPrint: Bool { !isPrinting && (phase == "idle" || phase.isEmpty) }

    /// Stuck in its startup sub-state. While here the printer reports placeholder values (its
    /// battery reading does not update), so do not trust `battery` until it leaves "init".
    public var startingUp: Bool { !isPrinting && phase == "init" }

    /// A plain-words state for the UI.
    public var stateWords: String {
        if isPrinting { return phaseWords }
        if readyToPrint { return "Idle, ready" }
        if phase == "init" { return "Not ready — load paper and charge" }
        return "Not ready (\(phase))"
    }

    public var phaseWords: String { PrinterStatus.words(for: phase) }

    public static func words(for phase: String) -> String {
        switch phase {
        case "init": return "Getting ready"
        case "smart_sheet": return "Calibrating with the blue sheet"
        case "decoding": return "Reading the photo"
        case "pre_heat": return "Warming up"
        case "load_paper": return "Loading paper"
        case "printing": return "Printing"
        case "idle": return "Finishing"
        default: return "Working"
        }
    }
}

private func text(_ v: Any?) -> String {
    switch v {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return ""
    }
}

public struct PrintProgress: Equatable, Sendable {
    public var text: String
    /// 0...1 over the whole job.
    public var fraction: Double

    public init(_ text: String, _ fraction: Double) {
        self.text = text
        self.fraction = fraction
    }
}

public enum PrinterError: LocalizedError, Equatable {
    case busy
    case code(Int, String)
    case noAnswer
    case link(String)
    case rejected(String)
    case tookTooLong

    public var errorDescription: String? {
        switch self {
        case .busy: return "The printer is busy."
        case let .code(c, m): return m.isEmpty ? "The printer said error \(c)." : "The printer said error \(c) (\(m))."
        case .noAnswer: return "The printer did not answer. Check that it is on and that the token is right."
        case let .link(e): return "The Bluetooth link failed: \(e)"
        case let .rejected(why): return why
        case .tookTooLong: return "The printer took too long. Check it for a paper jam."
        }
    }
}

public final class PrinterClient {
    let link: PrinterLink
    let cipher: Cipher
    var sn: UInt32 = 0
    var buffer = [UInt8]()

    /// Pauses (seconds): after clean_data, between file frames, between progress polls.
    public var pauseClean: TimeInterval = 0.3
    public var pauseChunk: TimeInterval = 0.03
    public var pausePoll: TimeInterval = 1.5
    public var replyWait: TimeInterval = 15
    public var printWait: TimeInterval = 180
    public var busyWait: TimeInterval = 30
    /// Secret-free notes about each received frame, for diagnostics. Never the body content.
    public var frameLog: ((String) -> Void)?

    public init(link: PrinterLink, token: [UInt8]) {
        self.link = link
        cipher = Cipher(key: token)
    }

    func nextSN() -> UInt32 {
        sn += 1
        return sn
    }

    @discardableResult
    func sendJSON(_ method: String, _ params: Any) async throws -> UInt32 {
        let id = nextSN()
        let obj: [String: Any] = ["id": Int(id), "method": method, "params": params]
        let body = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        let f = Frame(channel: Frame.json, interactive: Frame.request, encoding: Frame.encJSON, sn: id, body: cipher.apply(Array(body)))
        do { try await link.send(f.bytes()) } catch { throw PrinterError.link(error.localizedDescription) }
        return id
    }

    /// JSON messages that have arrived (events and stray replies too).
    func pump(_ wait: TimeInterval) async throws -> [[String: Any]] {
        do { buffer += try await link.receive(timeout: wait) } catch { throw PrinterError.link(error.localizedDescription) }
        let before = buffer.count
        let frames = takeFrames(&buffer)
        if let log = frameLog, frames.isEmpty, before > 0 {
            log("got \(before) bytes but no valid frame yet (\(buffer.count) buffered) — the reply may be framed differently")
        }
        var out = [[String: Any]]()
        for f in frames {
            let body = f.enctype != 0 ? cipher.apply(f.body) : f.body
            let obj = f.channel == Frame.json ? (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] : nil
            if let log = frameLog {
                let looksJSON = body.first == 0x7B // '{'
                let idNote = (obj?["id"] as? NSNumber).map { ", id \($0)" } ?? ""
                log("reply frame: channel \(f.channel), interactive \(f.interactive), enctype \(f.enctype), \(f.body.count) body bytes; decrypts to JSON: \(looksJSON)\(idNote)")
            }
            if let obj { out.append(obj) }
        }
        return out
    }

    func call(_ method: String, _ params: Any, wait: TimeInterval? = nil) async throws -> Any {
        let id = try await sendJSON(method, params)
        let end = Date().addingTimeInterval(wait ?? replyWait)
        while true {
            let left = max(0, end.timeIntervalSinceNow)
            for msg in try await pump(min(left, 0.5)) {
                guard (msg["id"] as? NSNumber)?.intValue == Int(id) else { continue }
                if let e = msg["error"] as? [String: Any] {
                    let c = (e["code"] as? NSNumber)?.intValue ?? 0
                    if c == PrinterSpec.busyCode { throw PrinterError.busy }
                    throw PrinterError.code(c, e["message"] as? String ?? "")
                }
                return msg["result"] ?? NSNull()
            }
            if Date() >= end { throw PrinterError.noAnswer }
        }
    }

    public func status() async throws -> PrinterStatus {
        PrinterStatus(json: try await call("mixed_status", []) as? [String: Any] ?? [:])
    }

    /// Device facts: firmware, hardware, serial.
    public func deviceInfo() async throws -> [String: String] {
        let r = try await call("get_prop", ["device_info"]) as? [Any]
        let d = r?.first as? [String: Any] ?? [:]
        return d.mapValues { text($0) }
    }

    /// Keep the printer from switching itself off for another ten minutes.
    public func stayAwake() async throws {
        _ = try await call("retime", [])
    }

    /// Print a JPEG that is already 1040 x 1560. With `force`, keep retrying through a "busy"
    /// rejection for much longer (clearing any stuck job each time) instead of giving up.
    public func print(jpeg: [UInt8], copies: Int, force: Bool = false, progress: (PrintProgress) -> Void) async throws {
        progress(PrintProgress("Asking the printer", 0.02))
        try await sendJSON("clean_data", ["delay_times": 0])
        _ = try await pump(pauseClean)

        let params: [String: Any] = ["copies": max(1, copies), "channel": 64, "job_type": 0, "file_size": jpeg.count]
        let busyLimit = force ? max(printWait, 180) : busyWait
        let started = Date()
        var backoff = 0.5
        var job: Any
        while true {
            do {
                job = try await call("print_job", params, wait: 30)
                break
            } catch PrinterError.busy where -started.timeIntervalSinceNow < busyLimit {
                let secs = Int(-started.timeIntervalSinceNow)
                progress(PrintProgress(force ? "Printer busy — forcing (\(secs)s)…" : "The printer is busy, waiting", 0.03))
                if force {
                    // try to clear a stuck job before the next attempt
                    _ = try? await sendJSON("clean_data", ["delay_times": 0])
                    _ = try? await pump(pauseClean)
                }
                try await Task.sleep(nanoseconds: UInt64(backoff * 1e9))
                backoff = min(backoff * 1.5, 3)
            }
        }
        guard let jobID = ((job as? [String: Any])?["job_id"] as? NSNumber)?.uint32Value else {
            throw PrinterError.rejected("The printer did not start a job.")
        }

        let total = max(1, (jpeg.count + PrinterSpec.chunk - 1) / PrinterSpec.chunk)
        for i in 0..<total {
            try Task.checkCancellation()
            let piece = jpeg[(i * PrinterSpec.chunk)..<min(jpeg.count, (i + 1) * PrinterSpec.chunk)]
            let body = cipher.apply(le(jobID) + piece)
            let f = Frame(channel: Frame.file, interactive: Frame.request, encoding: Frame.encHex, sn: nextSN(),
                          total: UInt16(total), num: UInt16(i + 1), body: body)
            do { try await link.send(f.bytes()) } catch { throw PrinterError.link(error.localizedDescription) }
            _ = try await pump(pauseChunk)
            if i % 8 == 0 || i + 1 == total {
                progress(PrintProgress("Sending the photo", 0.05 + 0.45 * Double(i + 1) / Double(total)))
            }
        }

        let ok = try await call("confirm_job", [Int(jobID)]) as? [Any]
        guard ok?.first as? String == "OK" else { throw PrinterError.rejected("The printer did not accept the photo.") }

        let phases = ["init", "smart_sheet", "decoding", "pre_heat", "load_paper", "printing", "idle"]
        let end = Date().addingTimeInterval(printWait)
        var wasBusy = false
        while Date() < end {
            try Task.checkCancellation()
            _ = try await pump(pausePoll)
            if let info = (try? await call("job_info", [Int(jobID)])) as? [Any],
               (info.first as? [String: Any])?["job_state"] as? String == "finished" {
                progress(PrintProgress("Printed", 1))
                return
            }
            let st = try await status()
            if let p = st.problem { throw PrinterError.rejected(p) }
            if st.isPrinting {
                wasBusy = true
                let step = Double(phases.firstIndex(of: st.phase) ?? 0)
                progress(PrintProgress(st.phaseWords, 0.5 + 0.48 * step / 6))
            } else if wasBusy && st.category == "idle" {
                progress(PrintProgress("Printed", 1))
                return
            }
        }
        throw PrinterError.tookTooLong
    }
}
