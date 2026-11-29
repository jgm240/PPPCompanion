// What the window shows: the chosen photo and its layout, the printer's state, and a print in progress.
import AppKit
import Foundation
import ImageIO
import PPPCompanionCore
import UniformTypeIdentifiers

@MainActor
final class PrinterModel: ObservableObject {
    // what to print
    enum Maker: String, CaseIterable, Identifiable { case photo, frame, label, qr, card, monster; var id: String { rawValue } }
    enum FrameStyle: String, CaseIterable, Identifiable { case none, instantFilm, film; var id: String { rawValue } }

    @Published var maker = Maker.photo { didSet { regenerate() } }
    @Published private(set) var photoName = ""
    @Published private(set) var photo: CGImage?          // the final image sent to the printer
    private var basePhoto: CGImage?                       // the loaded photo (for Photo / Frame modes)
    @Published var turns = 0 { didSet { refreshPreview() } }
    @Published var fit = PhotoFit.fill { didSet { refreshPreview() } }
    @Published var copies = 1
    @Published private(set) var preview: CGImage?

    // maker inputs
    @Published var frame = FrameStyle.none { didSet { regenerate() } }
    @Published var caption = "" { didSet { if maker == .frame { regenerate() } } }
    @Published var labelText = "" { didSet { if maker == .label { regenerate() } } }
    @Published var labelBoxed = true { didSet { if maker == .label { regenerate() } } }
    @Published var qrText = "" { didSet { if maker == .qr { regenerate() } } }
    @Published var qrCaption = "" { didSet { if maker == .qr { regenerate() } } }
    @Published var cardUser = ""
    @Published var cardDark = false { didSet { if maker == .card { regenerate() } } }
    @Published private(set) var card: Designs.Card?
    @Published private(set) var fetching = false
    @Published var monster = Designs.Monster() { didSet { if maker == .monster { regenerate() } } }

    // the printer
    @Published var address: String { didSet { UserDefaults.standard.set(address, forKey: "address") } }
    @Published var printerName: String { didSet { UserDefaults.standard.set(printerName, forKey: "printerName") } }
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var firmware = ""
    @Published private(set) var busy = false
    @Published private(set) var progress: PrintProgress?
    @Published var message = ""
    /// Debug: present the sign-in sheet to fetch the printer's Mi Home plugin.
    @Published var showPluginFetch = false

    init() {
        address = UserDefaults.standard.string(forKey: "address") ?? ""
        printerName = UserDefaults.standard.string(forKey: "printerName") ?? ""
    }

    var token: String { Keychain.token(for: address) }

    /// A printer is chosen (enough to connect and hold the link open).
    var hasAddress: Bool { (try? parseAddress(address)) != nil }
    /// Its token is saved (needed to talk to it: status, battery, printing).
    var hasToken: Bool { (try? parseToken(token)) != nil }
    var isSetUp: Bool { hasAddress && hasToken }

    var canPrint: Bool { photo != nil && !busy && isSetUp }

    static let imageTypes: [UTType] = [.image]

    // MARK: photo

    func open(_ url: URL) {
        guard let img = Layout.load(url) else {
            message = "Could not open “\(url.lastPathComponent)” as a photo."
            return
        }
        setPhoto(img, name: url.lastPathComponent)
    }

    func open(data: Data, name: String) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else {
            message = "That is not a photo this Mac can read."
            return
        }
        setPhoto(img, name: name)
    }

    private func setPhoto(_ img: CGImage, name: String) {
        basePhoto = img
        photoName = name
        if maker != .frame { maker = .photo }
        if message.hasPrefix("Could not open") || message.hasPrefix("That is not") { message = "" }
        regenerate()
    }

    /// Build the final `photo` from the active maker and its inputs.
    func regenerate() {
        let made: CGImage?
        switch maker {
        case .photo:
            made = basePhoto
        case .frame:
            made = basePhoto.map { base in
                switch frame {
                case .none: return base
                case .instantFilm: return Designs.instantFilm(base, caption: caption)
                case .film: return Designs.film(base)
                }
            }
        case .label:
            made = labelText.isEmpty ? nil : Designs.label(labelText, boxed: labelBoxed)
        case .qr:
            made = qrText.isEmpty ? nil : Designs.qrSticker(qrText, caption: qrCaption)
        case .card:
            made = card.map { Designs.businessCard($0) }
        case .monster:
            made = Designs.collectibleCard(monster)
        }
        if let made {
            photo = made
            fit = (maker == .frame && frame != .none) || maker == .label || maker == .card ? .whole : .fill
            turns = Layout.autoTurns(for: made)
        } else {
            photo = nil
        }
        refreshPreview()
    }

    /// Build a business card from a public GitHub profile.
    func fetchCard() {
        let user = cardUser.trimmingCharacters(in: .whitespaces)
        guard !user.isEmpty else { return }
        fetching = true
        message = "Fetching @\(user) from GitHub…"
        let dark = cardDark
        Task {
            defer { fetching = false }
            do {
                let c = try await GitHub.card(username: user, dark: dark)
                card = c
                maker = .card
                regenerate()
                message = "Card ready for \(c.name)."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func setCardDark(_ on: Bool) {
        cardDark = on
        if var c = card { c.dark = on; card = c; if maker == .card { regenerate() } }
    }

    /// Choose the artwork for the trading card.
    func chooseMonsterArt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.imageTypes
        panel.message = "Choose artwork for the card"
        if panel.runModal() == .OK, let url = panel.url, let img = Layout.load(url) {
            monster.image = img // didSet triggers regenerate when in monster mode
            if maker == .monster { regenerate() }
        }
    }

    func addAbility() { if monster.abilities.count < 3 { monster.abilities.append(.init()) } }
    func removeAbility(_ id: UUID) { monster.abilities.removeAll { $0.id == id } }

    /// Capture a screen region (native crosshair) and use it as the photo; optionally print it.
    func captureScreenshot(thenPrint: Bool = false) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ppp-shot-\(UUID().uuidString).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", tmp.path] // interactive region selection
        p.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if let img = Layout.load(tmp) {
                    self.maker = .photo
                    self.setPhoto(img, name: "Screenshot")
                    self.message = ""
                    if thenPrint { self.print() }
                } else {
                    self.message = "Screenshot cancelled."
                }
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        do { try p.run() } catch { message = "Could not start screen capture: \(error.localizedDescription)" }
    }

    /// A short status line for the menu-bar widget.
    var menuLine: String {
        guard hasAddress else { return "No printer set up" }
        guard let s = status else { return connection == .connected ? "Connected" : "Not connected" }
        let batt = s.battery.map { " · \($0)%" } ?? ""
        return (s.isPrinting ? s.phaseWords : "Idle") + batt
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.imageTypes
        panel.allowsMultipleSelection = false
        panel.message = "Choose a photo to print"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func paste() {
        let pb = NSPasteboard.general
        if let url = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL])?.first {
            open(url)
        } else if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            open(data: data, name: "Pasted photo")
        }
    }

    private func refreshPreview() {
        // twice the on-screen paper size, for Retina
        preview = photo.flatMap { Layout.render($0, turns: turns, fit: fit, width: 520, height: 780) }
    }

    // MARK: printer

    /// Saves the chosen printer. The token may be left empty: PPPCompanion can still connect.
    func saveSetup(address newAddress: String, name: String, token newToken: String) throws {
        let a = newAddress.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: ":").uppercased()
        let t = newToken.filter { !$0.isWhitespace }.lowercased()
        _ = try parseAddress(a)
        if !t.isEmpty { _ = try parseToken(t) }
        guard Keychain.setToken(t, for: a) else { throw SetupError.keychain }
        if a != address { disconnect() }
        address = a
        printerName = name
        status = nil
        firmware = ""
        objectWillChange.send()
        message = hasToken ? "Saved. Press Connect." : "Saved without a token: Connect works, printing needs the token."
    }

    enum SetupError: LocalizedError {
        case keychain
        var errorDescription: String? { "Could not save the token in your keychain." }
    }

    // MARK: connection

    enum Connection: Equatable {
        case disconnected, connecting, connected
    }

    /// The state of the held-open link (the Connect button).
    @Published private(set) var connection = Connection.disconnected
    /// True from Connect until Disconnect: a dropped link is opened again.
    @Published private(set) var wantsConnection = false
    private var link: BluetoothLink?
    private var client: PrinterClient?
    private var keeper: Task<Void, Never>?
    /// One conversation with the printer at a time: replies are read off one shared link.
    private var talking = false

    /// Seconds between checks while connected (the printer drops a link left idle).
    static let keepAliveEvery: UInt64 = 3
    /// Seconds between resets of the printer's ten-minute auto-off timer while connected.
    static let stayAwakeEvery: TimeInterval = 240

    /// Pairs if needed, opens the serial port and holds it open until `disconnect()`,
    /// reconnecting whenever the printer drops it.
    func connect() {
        guard hasAddress, !wantsConnection else { return }
        wantsConnection = true
        keeper?.cancel()
        keeper = Task { [weak self] in await self?.holdLink() }
    }

    func disconnect() {
        wantsConnection = false
        keeper?.cancel()
        keeper = nil
        closeLink()
        connection = .disconnected
        message = "Disconnected."
    }

    private func closeLink() {
        link?.close()
        link = nil
        client = nil
    }

    private func holdLink() async {
        ConnectLog.start(address: address, name: printerName, hasToken: hasToken)
        var attempt = 0
        while wantsConnection && !Task.isCancelled {
            connection = .connecting
            message = attempt == 0 ? "Connecting to the printer…" : "Reconnecting to the printer (try \(attempt + 1))…"
            ConnectLog.write(attempt == 0 ? "connecting" : "reconnecting (try \(attempt + 1))")
            let opened = Date()
            do {
                let l = try await BluetoothLink.open(address: address) { [weak self] step in
                    self?.message = step
                    ConnectLog.write(step)
                }
                link = l
                connection = .connected
                attempt = 0
                ConnectLog.write("serial port open")
                if let tok = try? parseToken(token) {
                    let c = PrinterClient(link: l, token: tok)
                    c.frameLog = { ConnectLog.write($0) }
                    client = c
                    do {
                        let st = try await talk { try await c.status() }
                        status = st
                        ConnectLog.write("status reply: battery \(st.battery.map { "\($0)%" } ?? "n/a"), category \(st.category.isEmpty ? "?" : st.category), phase \(st.phase.isEmpty ? "?" : st.phase), error \(st.error.isEmpty ? "none" : st.error)")
                        if let fw = ((try? await talk { try await c.deviceInfo() }) ?? [:])["fw_ver"] {
                            firmware = fw
                            ConnectLog.write("device info: firmware \(fw)")
                        }
                        try? await talk { try await c.stayAwake() }
                        message = st.problem ?? "Connected. The link stays open."
                        ConnectLog.write("connected and the token works")
                    } catch PrinterError.noAnswer {
                        message = "Connected, but got no readable reply from the printer."
                        if l.totalReceived > 0 {
                            ConnectLog.write("no readable reply, but the printer sent \(l.totalReceived) bytes (a framing or decryption mismatch)")
                        } else {
                            ConnectLog.write("no reply and the printer sent 0 bytes — it is not answering on this channel")
                        }
                    }
                } else {
                    message = "Connected. The link stays open (add the token in Settings to print)."
                    ConnectLog.write("no token saved; holding the port only")
                }
                try await keepAlive(l)
            } catch is CancellationError {
                ConnectLog.write("stopped by Disconnect")
                return
            } catch {
                closeLink()
                ConnectLog.write(String(format: "dropped after %.1fs: %@", -opened.timeIntervalSinceNow, error.localizedDescription))
                guard wantsConnection else { return }
                connection = .connecting
                attempt += 1
                message = "\(error.localizedDescription) Trying again…"
                let wait = UInt64(min(10, 2 + attempt * 2))
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            }
        }
    }

    /// Returns (by throwing) when the link drops.
    private func keepAlive(_ l: BluetoothLink) async throws {
        var lastAwake = Date()
        var polls = 0
        while wantsConnection {
            try await Task.sleep(nanoseconds: Self.keepAliveEvery * 1_000_000_000)
            guard l.isOpen else {
                ConnectLog.write("the system reports the link closed")
                throw BluetoothLink.LinkError.closed
            }
            guard let c = client, !talking else { continue } // a print keeps the link busy itself
            do {
                let st = try await talk { try await c.status() }
                status = st
                polls += 1
                if polls <= 3 || st.problem != nil {
                    ConnectLog.write("keep-alive \(polls): battery \(st.battery.map { "\($0)%" } ?? "n/a"), \(st.category.isEmpty ? "?" : st.category)\(st.problem.map { " — \($0)" } ?? "")")
                }
                if let p = st.problem, !busy { message = p }
                if -lastAwake.timeIntervalSinceNow > Self.stayAwakeEvery {
                    try await talk { try await c.stayAwake() }
                    lastAwake = Date()
                }
            } catch PrinterError.noAnswer {
                ConnectLog.write("keep-alive: no answer (\(l.totalReceived) bytes received so far, link still up)")
                continue // a wrong token gets no answer, but the link is still up
            }
        }
    }

    /// Runs one exchange with the printer once nothing else is talking to it.
    private func talk<T>(_ work: () async throws -> T) async throws -> T {
        while talking { try await Task.sleep(nanoseconds: 50_000_000) }
        talking = true
        defer { talking = false }
        return try await work()
    }

    /// Uses the open link when connected; otherwise connects just for `work`.
    private func withPrinter<T>(_ work: (PrinterClient) async throws -> T) async throws -> T {
        if connection == .connected, let c = client {
            return try await talk { try await work(c) }
        }
        let tok = try parseToken(token)
        let l = try await BluetoothLink.open(address: address)
        defer { l.close() }
        return try await work(PrinterClient(link: l, token: tok))
    }

    /// Ask the printer how it is.
    func check() {
        guard isSetUp, !busy, connection != .connecting else { return }
        busy = true
        if connection != .connected { message = "Connecting to the printer…" }
        Task {
            defer { busy = false }
            do {
                let (st, info) = try await withPrinter { c in
                    (try await c.status(), (try? await c.deviceInfo()) ?? [:])
                }
                status = st
                firmware = info["fw_ver"] ?? firmware
                message = st.problem ?? (st.isPrinting ? st.phaseWords : "Ready to print.")
            } catch {
                if connection != .connected { status = nil }
                message = error.localizedDescription
            }
        }
    }

    private var printTask: Task<Void, Never>?

    /// Can a (normal) print start? Force print only needs a photo and the token.
    var canForcePrint: Bool { photo != nil && hasToken && hasAddress }

    func print(force: Bool = false) {
        guard let photo, canForcePrint else {
            if !hasAddress { message = "Choose your printer first (PPPCompanion ▸ Settings…)." }
            else if !hasToken { message = "Printing needs the printer's token (PPPCompanion ▸ Settings…)." }
            return
        }
        guard force || !busy else { return }
        if force { printTask?.cancel() } // drop a stuck attempt and take over
        busy = true
        message = ""
        progress = PrintProgress(force ? "Force printing…" : "Preparing the photo", 0)
        let (turns, fit, copies) = (turns, fit, copies)
        printTask = Task {
            defer {
                busy = false
                progress = nil
            }
            guard let jpeg = Layout.printJPEG(photo, turns: turns, fit: fit) else {
                message = "Could not prepare the photo."
                return
            }
            do {
                try await withPrinter { c in
                    try await c.print(jpeg: jpeg, copies: copies, force: force) { [weak self] p in
                        guard let self else { return }
                        self.progress = PrintProgress(p.text, max(p.fraction, self.progress?.fraction ?? 0))
                    }
                    status = try? await c.status()
                }
                message = copies > 1 ? "Printed \(copies) copies." : "Printed."
                NSApp.requestUserAttention(.informationalRequest)
            } catch is CancellationError {
                message = "Print cancelled."
            } catch {
                message = "Not printed: \(error.localizedDescription)"
            }
        }
    }
}

/// A short, secret-free record of the last Connect attempt, in ~/Library/Logs/PPPCompanion/connect.log.
/// It never holds the token or any key — only steps, the printer's name, the address suffix, and
/// status values such as the battery level.
enum ConnectLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PPPCompanion/connect.log")

    @MainActor static func start(address: String, name: String, hasToken: Bool) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: url)
        let tail = address.replacingOccurrences(of: ":", with: "").suffix(4)
        write("PPPCompanion \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") connect")
        write("printer \(name.isEmpty ? "?" : name) (…\(tail)); token \(hasToken ? "saved" : "none")")
    }

    static func write(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
    }
}
