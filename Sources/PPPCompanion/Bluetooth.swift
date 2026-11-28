// Bluetooth Classic for the printer: an RFCOMM link, the list of paired devices, and a nearby search.
import Foundation
import IOBluetooth
import PPPCompanionCore

/// An RFCOMM channel to the printer. Lives on the main thread, where IOBluetooth delivers its callbacks.
@MainActor
final class BluetoothLink: NSObject, PrinterLink {
    private let device: IOBluetoothDevice
    private var channel: IOBluetoothRFCOMMChannel?
    private var incoming = [UInt8]()
    private var closed = false
    private var opened: CheckedContinuation<Void, Error>?
    /// Total bytes the printer has ever sent us (for diagnostics).
    private(set) var totalReceived = 0

    private init(device: IOBluetoothDevice) {
        self.device = device
    }

    /// Pairs with the printer first if this Mac has not, then opens its serial port.
    static func open(address: String, channelID: UInt8 = PrinterSpec.rfcommChannel, progress: ((String) -> Void)? = nil) async throws -> BluetoothLink {
        _ = try parseAddress(address)
        guard let device = IOBluetoothDevice(addressString: address) else { throw LinkError.noDevice }
        if !device.isPaired() {
            progress?("Pairing with the printer…")
            try await Pairing.pair(device)
        }
        progress?("Opening the printer's serial port…")
        let link = BluetoothLink(device: device)
        try await link.connect(channelID)
        return link
    }

    /// True while the serial port is open.
    var isOpen: Bool { !closed && channel?.isOpen() == true }

    private func connect(_ channelID: UInt8) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            opened = cont
            var ch: IOBluetoothRFCOMMChannel?
            let r = device.openRFCOMMChannelAsync(&ch, withChannelID: channelID, delegate: self)
            if r != kIOReturnSuccess {
                opened = nil
                cont.resume(throwing: LinkError.unreachable(r))
            } else {
                channel = ch
            }
        }
    }

    func send(_ bytes: [UInt8]) async throws {
        guard let channel, !closed else { throw LinkError.closed }
        let mtu = max(64, Int(channel.getMTU()))
        var at = 0
        while at < bytes.count {
            let n = min(mtu, bytes.count - at)
            var piece = Array(bytes[at..<(at + n)])
            let r = piece.withUnsafeMutableBytes { channel.writeSync($0.baseAddress, length: UInt16(n)) }
            if r != kIOReturnSuccess { throw LinkError.writeFailed(r) }
            at += n
        }
    }

    func receive(timeout: TimeInterval) async throws -> [UInt8] {
        let end = Date().addingTimeInterval(timeout)
        while incoming.isEmpty && !closed && Date() < end {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        if incoming.isEmpty && closed { throw LinkError.closed }
        defer { incoming.removeAll() }
        return incoming
    }

    func close() {
        closed = true
        channel?.close()
        channel = nil
        device.closeConnection()
    }

    enum LinkError: LocalizedError {
        case noDevice, closed
        case pairing(IOReturn)
        case unreachable(IOReturn)
        case writeFailed(IOReturn)

        var errorDescription: String? {
            switch self {
            case .noDevice: return "That is not a Bluetooth address this Mac can use."
            case .closed: return "The printer closed the connection."
            case let .pairing(r): return "Could not pair with the printer (error \(r)). Is it on and nearby?"
            case .unreachable: return "Could not reach the printer. Is it on, nearby and paired with this Mac?"
            case let .writeFailed(r): return "Could not send to the printer (error \(r))."
            }
        }
    }
}

extension BluetoothLink: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        MainActor.assumeIsolated {
            let cont = opened
            opened = nil
            if error == kIOReturnSuccess {
                cont?.resume()
            } else {
                closed = true
                cont?.resume(throwing: LinkError.unreachable(error))
            }
        }
    }

    nonisolated func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard let dataPointer, dataLength > 0 else { return }
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        MainActor.assumeIsolated {
            incoming += bytes
            totalReceived += bytes.count
        }
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        MainActor.assumeIsolated {
            closed = true
            if let cont = opened {
                opened = nil
                cont.resume(throwing: LinkError.closed)
            }
        }
    }
}

/// Pairs this Mac with a device (macOS shows its own prompt if one is needed).
@MainActor
final class Pairing: NSObject, IOBluetoothDevicePairDelegate {
    private var done: CheckedContinuation<Void, Error>?
    private var pair: IOBluetoothDevicePair?
    private static var running = Set<Pairing>()

    static func pair(_ device: IOBluetoothDevice) async throws {
        let p = Pairing()
        running.insert(p)
        defer { running.remove(p) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            p.done = cont
            guard let pair = IOBluetoothDevicePair(device: device) else {
                p.done = nil
                cont.resume(throwing: BluetoothLink.LinkError.noDevice)
                return
            }
            p.pair = pair
            pair.delegate = p
            let r = pair.start()
            if r != kIOReturnSuccess {
                p.done = nil
                cont.resume(throwing: BluetoothLink.LinkError.pairing(r))
            }
        }
    }

    private func finish(_ error: IOReturn) {
        guard let cont = done else { return }
        done = nil
        if error == kIOReturnSuccess { cont.resume() } else { cont.resume(throwing: BluetoothLink.LinkError.pairing(error)) }
    }

    nonisolated func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        MainActor.assumeIsolated { finish(error) }
    }

    /// Simple-pairing confirmations: this printer has no screen, so accept.
    nonisolated func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        MainActor.assumeIsolated { pair?.replyUserConfirmation(true) }
    }
}

struct BluetoothDevice: Identifiable, Hashable {
    var address: String
    var name: String
    var id: String { address }

    /// Names that look like the printer sort first.
    var looksLikePrinter: Bool {
        let n = name.lowercased()
        return ["print", "xiaomi", "mi ", "hannto", "zink"].contains { n.contains($0) }
    }

    static func sorted(_ list: [BluetoothDevice]) -> [BluetoothDevice] {
        list.sorted { ($0.looksLikePrinter ? 0 : 1, $0.name) < ($1.looksLikePrinter ? 0 : 1, $1.name) }
    }
}

func normalAddress(_ s: String?) -> String {
    (s ?? "").replacingOccurrences(of: "-", with: ":").uppercased()
}

@MainActor
func pairedDevices() -> [BluetoothDevice] {
    let all = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    return BluetoothDevice.sorted(all.map { BluetoothDevice(address: normalAddress($0.addressString), name: $0.name ?? "") })
}

/// Looks for Bluetooth Classic devices nearby for about ten seconds.
@MainActor
final class NearbySearch: NSObject, ObservableObject, IOBluetoothDeviceInquiryDelegate {
    @Published private(set) var found = [BluetoothDevice]()
    @Published private(set) var searching = false
    private var inquiry: IOBluetoothDeviceInquiry?

    func start() {
        guard !searching else { return }
        found = []
        let q = IOBluetoothDeviceInquiry(delegate: self)
        q?.inquiryLength = 10
        q?.updateNewDeviceNames = true
        inquiry = q
        searching = q?.start() == kIOReturnSuccess
    }

    func stop() {
        inquiry?.stop()
        searching = false
    }

    private func add(_ d: IOBluetoothDevice) {
        let dev = BluetoothDevice(address: normalAddress(d.addressString), name: d.name ?? "")
        found.removeAll { $0.address == dev.address }
        found = BluetoothDevice.sorted(found + [dev])
    }

    nonisolated func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) {
        guard let device else { return }
        MainActor.assumeIsolated { add(device) }
    }

    nonisolated func deviceInquiryDeviceNameUpdated(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!, devicesRemaining: UInt32) {
        guard let device else { return }
        MainActor.assumeIsolated { add(device) }
    }

    nonisolated func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
        MainActor.assumeIsolated { searching = false }
    }
}
