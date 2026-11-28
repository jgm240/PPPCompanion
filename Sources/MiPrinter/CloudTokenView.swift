// Gets the printer's token from the Xiaomi account: scan a QR code in Mi Home, then pick the printer.
import CoreImage.CIFilterBuiltins
import MiPrinterCore
import SwiftUI

struct CloudTokenView: View {
    /// Called with the chosen device; the sheet then closes.
    var onPick: (CloudDevice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.starting
    @State private var showAll = false
    @State private var work: Task<Void, Never>?

    enum Stage {
        case starting
        case scan(NSImage)
        case searching
        case devices([CloudDevice])
        case failed(String)
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Get the Token from Your Xiaomi Account").font(.title3).bold()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text("Signing in only reads your device list. Nothing is stored except the printer's token.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 520)
        .onAppear { start() }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .starting:
            ProgressView("Asking Xiaomi for a sign-in code…")
        case let .scan(qr):
            VStack(spacing: 12) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 220, height: 220)
                    .padding(10).background(.white).clipShape(RoundedRectangle(cornerRadius: 8))
                Text("Scan this code with the **Mi Home** app (or your phone's camera) and confirm the sign-in on your phone.")
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to scan…").foregroundStyle(.secondary)
                }
            }
        case .searching:
            ProgressView("Signed in. Looking for your printer in every Xiaomi region…")
        case let .devices(list):
            deviceList(list)
        case let .failed(why):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(why).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Try Again") { start() }
            }
        }
    }

    private func deviceList(_ all: [CloudDevice]) -> some View {
        let printers = all.filter(\.isPhotoPrinter)
        let shown = showAll || printers.isEmpty ? all : printers
        return VStack(alignment: .leading, spacing: 8) {
            Text(printers.isEmpty ? "No photo printer found. Your devices:" : "Choose your printer:").font(.headline)
            List(shown) { d in
                Button { pick(d) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name.isEmpty ? d.model : d.name).fontWeight(d.isPhotoPrinter ? .semibold : .regular)
                            Text("\(d.model) · \(d.mac.isEmpty ? "no MAC" : d.mac) · region \(d.server)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(d.token.isEmpty)
            }
            if !printers.isEmpty && printers.count < all.count {
                Toggle("Show all \(all.count) devices", isOn: $showAll)
            }
        }
    }

    private func start() {
        work?.cancel()
        stage = .starting
        work = Task { @MainActor in
            let cloud = XiaomiCloud()
            do {
                let login = try await cloud.startQRLogin()
                guard let img = qrImage(login.loginURL) else { throw CloudError.badReply("QR code") }
                stage = .scan(img)
                let session = try await cloud.finishQRLogin(login)
                stage = .searching
                let devices = try await cloud.devices(session)
                if let only = devices.filter(\.isPhotoPrinter).first, devices.filter(\.isPhotoPrinter).count == 1 {
                    pick(only)
                } else {
                    stage = devices.isEmpty ? .failed(CloudError.noDevices([]).localizedDescription) : .devices(devices)
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { stage = .failed(error.localizedDescription) }
            }
        }
    }

    private func pick(_ d: CloudDevice) {
        onPick(d)
        close()
    }

    private func close() {
        work?.cancel()
        dismiss()
    }

    private func qrImage(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: ci.extent.width, height: ci.extent.height))
    }
}
