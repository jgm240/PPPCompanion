import Foundation
@testable import PPPCompanionCore

/// A pretend printer that speaks the protocol.
final class FakePrinter: PrinterLink {
    let cipher: Cipher
    var inbox = [UInt8]()
    var outbox = [UInt8]()
    var calls = [String]()
    var received = [UInt8]()
    var fileFrames = [(num: UInt16, total: UInt16)]()
    var busyAnswers = 0
    var pollsUntilDone = 2
    var expected = 0
    let job: UInt32 = 4242

    init(token: [UInt8]) {
        cipher = Cipher(key: token)
    }

    func send(_ bytes: [UInt8]) async throws {
        inbox += bytes
        for f in takeFrames(&inbox) { handle(f) }
    }

    func receive(timeout: TimeInterval) async throws -> [UInt8] {
        // hand replies over in two pieces so frames arrive split
        let half = (outbox.count + 1) / 2
        defer { outbox.removeFirst(half) }
        return Array(outbox.prefix(half))
    }

    private func reply(_ obj: [String: Any]) {
        let body = try! JSONSerialization.data(withJSONObject: obj)
        outbox += Frame(channel: Frame.json, interactive: Frame.response, encoding: Frame.encJSON, sn: 1, body: cipher.apply(Array(body))).bytes()
        outbox += [1, 2, 3] // noise between frames must be skipped
    }

    private func handle(_ f: Frame) {
        let body = cipher.apply(f.body)
        if f.channel == Frame.file {
            fileFrames.append((f.num, f.total))
            precondition(Array(body[0..<4]) == le(job))
            received += body[4...]
            return
        }
        // a request garbled by the wrong token gets no answer, as on the real printer
        guard let j = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any],
              let id = j["id"] as? Int, let m = j["method"] as? String else { return }
        calls.append(m)
        switch m {
        case "mixed_status":
            let printing = expected > 0 && received.count >= expected && pollsUntilDone > 0
            reply(["id": id, "result": ["category": printing ? "processing" : "idle", "sub_category": printing ? "printing" : "idle", "error": 0, "battery": 73]])
        case "clean_data":
            break
        case "retime":
            reply(["id": id, "result": ["OK"]])
        case "get_prop":
            reply(["id": id, "result": [["fw_ver": "1.0.3", "sku": "XMKDDYJ01HM"]]])
        case "print_job":
            if busyAnswers > 0 {
                busyAnswers -= 1
                reply(["id": id, "error": ["code": -8006]])
            } else {
                let p = j["params"] as! [String: Any]
                precondition(p["channel"] as? Int == 64)
                expected = p["file_size"] as! Int
                reply(["id": id, "result": ["job_id": Int(job)]])
            }
        case "confirm_job":
            reply(["id": id, "result": [received.count == expected ? "OK" : "BAD"]])
        case "job_info":
            let state = pollsUntilDone == 0 ? "finished" : "printing"
            pollsUntilDone = max(0, pollsUntilDone - 1)
            reply(["id": id, "result": [["job_id": Int(job), "job_state": state]]])
            reply(["method": "event.big_data", "params": [:] as [String: Any]])
        default:
            reply(["id": id, "error": ["code": -1, "message": "unknown"]])
        }
    }
}
