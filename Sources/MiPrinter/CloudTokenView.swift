// Gets the printer's token from the Xiaomi account: sign in on Xiaomi's own page (or scan a QR code
// with Mi Home), then pick the printer.
import CoreImage.CIFilterBuiltins
import MiPrinterCore
import SwiftUI
import WebKit

struct CloudTokenView: View {
    /// Called with the chosen device; the sheet then closes.
    var onPick: (CloudDevice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.login
    @State private var showAll = false
    @State private var work: Task<Void, Never>?
    @State private var pageID = UUID()

    enum Stage {
        case login
        case startingQR
        case scan(NSImage)
        case searching
        case devices([CloudDevice])
        case failed(String)
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("Sign In to Your Xiaomi Account").font(.title3).bold()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text("This only reads your device list. MiPrinter keeps the printer's token and nothing else.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 700)
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .login:
            VStack(spacing: 8) {
                LoginPage(onSignedIn: finishWebLogin)
                    .id(pageID)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                HStack {
                    Text("Use the account you set the printer up with in Mi Home.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Use a QR Code Instead") { startQR() }.buttonStyle(.link)
                }
            }
        case .startingQR:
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
                Button("Sign In with a Password Instead") { showLogin() }.buttonStyle(.link)
            }
        case .searching:
            ProgressView("Signed in. Looking for your printer in every Xiaomi region…")
        case let .devices(list):
            deviceList(list)
        case let .failed(why):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(why).multilineTextAlignment(.center).textSelection(.enabled)
                Button("Try Again") { showLogin() }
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

    private func showLogin() {
        work?.cancel()
        pageID = UUID() // a fresh page and a fresh, empty cookie jar
        stage = .login
    }

    private func finishWebLogin(_ cookies: [HTTPCookie]) {
        guard case .login = stage else { return }
        stage = .searching
        run { cloud in try await cloud.finishWebLogin(cookies: cookies) }
    }

    private func startQR() {
        stage = .startingQR
        run { cloud in
            let login = try await cloud.startQRLogin()
            guard let img = qrImage(login.loginURL) else { throw CloudError.badReply("QR code") }
            stage = .scan(img)
            let s = try await cloud.finishQRLogin(login)
            stage = .searching
            return s
        }
    }

    /// Sign in with `signIn`, then list the devices.
    private func run(_ signIn: @escaping @MainActor (XiaomiCloud) async throws -> CloudSession) {
        work?.cancel()
        work = Task { @MainActor in
            let cloud = XiaomiCloud()
            do {
                let session = try await signIn(cloud)
                let devices = try await cloud.devices(session)
                let printers = devices.filter(\.isPhotoPrinter)
                if printers.count == 1 {
                    pick(printers[0])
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

/// Xiaomi's sign-in page in a private browser (nothing is kept after the sheet closes). Calls
/// `onSignedIn` with the page's cookies once Xiaomi has signed you in.
struct LoginPage: NSViewRepresentable {
    var onSignedIn: ([HTTPCookie]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: XiaomiCloud.loginPage))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.onSignedIn = onSignedIn
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        var onSignedIn: ([HTTPCookie]) -> Void
        weak var web: WKWebView?
        private var done = false

        init(_ onSignedIn: @escaping ([HTTPCookie]) -> Void) {
            self.onSignedIn = onSignedIn
        }

        private func check() {
            guard !done, let store = web?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.done, XiaomiCloud.signedIn(cookies) else { return }
                self.done = true
                self.onSignedIn(cookies)
            }
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check() }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { check() }
    }
}
