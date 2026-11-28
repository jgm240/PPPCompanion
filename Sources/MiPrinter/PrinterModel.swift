// What the window shows: the chosen photo and its layout, the printer's state, and a print in progress.
import AppKit
import Foundation
import ImageIO
import MiPrinterCore
import UniformTypeIdentifiers

@MainActor
final class PrinterModel: ObservableObject {
    // the photo
    @Published private(set) var photoName = ""
    @Published private(set) var photo: CGImage?
    @Published var turns = 0 { didSet { refreshPreview() } }
    @Published var fit = PhotoFit.fill { didSet { refreshPreview() } }
    @Published var copies = 1
    @Published private(set) var preview: CGImage?

    // the printer
    @Published var address: String { didSet { UserDefaults.standard.set(address, forKey: "address") } }
    @Published var printerName: String { didSet { UserDefaults.standard.set(printerName, forKey: "printerName") } }
    @Published private(set) var status: PrinterStatus?
    @Published private(set) var firmware = ""
    @Published private(set) var busy = false
    @Published private(set) var progress: PrintProgress?
    @Published var message = ""

    init() {
        address = UserDefaults.standard.string(forKey: "address") ?? ""
        printerName = UserDefaults.standard.string(forKey: "printerName") ?? ""
    }

    var token: String { Keychain.token(for: address) }

    var isSetUp: Bool {
        (try? parseAddress(address)) != nil && (try? parseToken(token)) != nil
    }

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
        photo = img
        photoName = name
        fit = .fill
        turns = Layout.autoTurns(for: img)
        if message.hasPrefix("Could not open") || message.hasPrefix("That is not") { message = "" }
        refreshPreview()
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

    func saveSetup(address newAddress: String, name: String, token newToken: String) throws {
        let a = newAddress.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: ":").uppercased()
        let t = newToken.filter { !$0.isWhitespace }.lowercased()
        _ = try parseAddress(a)
        _ = try parseToken(t)
        guard Keychain.setToken(t, for: a) else { throw SetupError.keychain }
        address = a
        printerName = name
        status = nil
        firmware = ""
        objectWillChange.send()
        check()
    }

    enum SetupError: LocalizedError {
        case keychain
        var errorDescription: String? { "Could not save the token in your keychain." }
    }

    /// Connect, do `work`, and always close the link.
    private func withPrinter<T>(_ work: (PrinterClient) async throws -> T) async throws -> T {
        let tok = try parseToken(token)
        let link = try await BluetoothLink.open(address: address)
        defer { link.close() }
        return try await work(PrinterClient(link: link, token: tok))
    }

    /// Ask the printer how it is.
    func check() {
        guard isSetUp, !busy else { return }
        busy = true
        message = "Connecting to the printer…"
        Task {
            defer { busy = false }
            do {
                let (st, info) = try await withPrinter { c in
                    (try await c.status(), (try? await c.deviceInfo()) ?? [:])
                }
                status = st
                firmware = info["fw_ver"] ?? ""
                message = st.problem ?? (st.isPrinting ? st.phaseWords : "Ready to print.")
            } catch {
                status = nil
                message = error.localizedDescription
            }
        }
    }

    func print() {
        guard canPrint, let photo else {
            if !isSetUp { message = "Set up your printer first (MiPrinter ▸ Settings…)." }
            return
        }
        busy = true
        message = ""
        progress = PrintProgress("Preparing the photo", 0)
        let (turns, fit, copies) = (turns, fit, copies)
        Task {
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
                    try await c.print(jpeg: jpeg, copies: copies) { [weak self] p in
                        guard let self else { return }
                        self.progress = PrintProgress(p.text, max(p.fraction, self.progress?.fraction ?? 0))
                    }
                    status = try? await c.status()
                }
                message = copies > 1 ? "Printed \(copies) copies." : "Printed."
                NSApp.requestUserAttention(.informationalRequest)
            } catch {
                message = "Not printed: \(error.localizedDescription)"
            }
        }
    }
}
