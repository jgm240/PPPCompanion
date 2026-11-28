// Gets the printer's token from the Xiaomi account: sign in on Xiaomi's own page (or scan a QR code
// with Mi Home), then pick the printer.
import CoreImage.CIFilterBuiltins
import PPPCompanionCore
import SwiftUI
import WebKit

struct CloudTokenView: View {
    /// Called with the chosen device; the sheet then closes.
    var onPick: (CloudDevice) -> Void
    /// When true, after sign-in fetch and save the printer's Mi Home plugin instead of listing devices.
    var fetchPlugin = false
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
        case saved(String)
        case failed(String)
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("Sign In to Your Xiaomi Account").font(.title3).bold()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Text("This only reads your device list. PPPCompanion keeps the printer's token and nothing else.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 700)
        .onAppear { SignInLog.start() }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .login:
            VStack(spacing: 8) {
                LoginPage(onSignedIn: finishWebLogin, log: SignInLog.write)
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
            ProgressView(fetchPlugin ? "Signed in. Fetching the printer's Mi Home plugin…" : "Signed in. Looking for your printer in every Xiaomi region…")
        case let .devices(list):
            deviceList(list)
        case let .saved(path):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(.green)
                Text("Saved the Mi Home plugin:").font(.headline)
                Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled).multilineTextAlignment(.center)
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Done") { close() }.keyboardShortcut(.defaultAction)
            }
        case let .failed(why):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(why).multilineTextAlignment(.center).textSelection(.enabled)
                HStack {
                    Button("Try Again") { showLogin() }
                    Button("Show Sign-In Log") { NSWorkspace.shared.activateFileViewerSelecting([SignInLog.url]) }
                }
                Text("The log lists each step and cookie names, never passwords or tokens.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func deviceList(_ all: [CloudDevice]) -> some View {
        let printers = all.filter(\.isPhotoPrinter)
        let shown = showAll || printers.isEmpty ? all : printers
        let blankPrinter = !printers.isEmpty && printers.allSatisfy { $0.token.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            Text(printers.isEmpty ? "No photo printer found. Your devices:" : "Choose your printer:").font(.headline)
            if blankPrinter {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Xiaomi returned no token for your printer.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("This almost always means the printer shows **Disconnected** in Mi Home, so the cloud has no live token for it. Switch the printer on, open it in the Mi Home app until it shows connected, then sign in here again.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
            }
            List(shown) { d in
                Button { pick(d) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name.isEmpty ? d.model : d.name).fontWeight(d.isPhotoPrinter ? .semibold : .regular)
                            Text("\(d.model) · \(d.mac.isEmpty ? "no MAC" : d.mac) · \(d.token.isEmpty ? "no token" : "has token") · region \(d.server)")
                                .font(.caption).foregroundStyle(d.token.isEmpty ? .orange : .secondary)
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
        SignInLog.start()
        pageID = UUID() // a fresh page and a fresh, empty cookie jar
        stage = .login
    }

    private func finishWebLogin(_ cookies: [HTTPCookie], _ captured: [String]) {
        guard case .login = stage else { return }
        stage = .searching
        run { cloud in try await cloud.finishWebLogin(cookies: cookies, captured: captured, log: SignInLog.write) }
    }

    private func startQR() {
        SignInLog.write("switched to the QR code")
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
                if fetchPlugin {
                    SignInLog.write("signed in; fetching plugin")
                    let info = try await cloud.pluginInfo(session)
                    SignInLog.write("plugin \(info.packageName) type \(info.type)")
                    let dest = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Downloads/\(info.packageName.isEmpty ? "hannto-basil-plugin" : info.packageName).zip")
                    let n = try await cloud.downloadPlugin(info, to: dest)
                    SignInLog.write("saved \(n) bytes to \(dest.path)")
                    stage = .saved(dest.path)
                    return
                }
                SignInLog.write("signed in; reading devices")
                let devices = try await cloud.devices(session)
                let printers = devices.filter(\.isPhotoPrinter)
                SignInLog.write("found \(devices.count) devices, \(printers.count) photo printers")
                for p in printers {
                    // never the token itself, only whether Xiaomi returned one
                    SignInLog.write("printer \(p.model): token \(p.token.isEmpty ? "EMPTY" : "\(p.token.count) chars"), mac \(p.mac.isEmpty ? "none" : "present")")
                }
                if let only = printers.first, printers.count == 1, !only.token.isEmpty {
                    pick(only)
                } else if devices.isEmpty {
                    stage = .failed(CloudError.noDevices([]).localizedDescription)
                } else {
                    stage = .devices(devices)
                }
            } catch is CancellationError {
            } catch {
                SignInLog.write("failed: \(error.localizedDescription)")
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

/// Xiaomi's sign-in page in a private browser (nothing is kept after the sheet closes).
///
/// Calls `onSignedIn` with the page's cookies and any sign-in replies it received, once Xiaomi has
/// finished (it hands over to its device service, including after a verification code).
struct LoginPage: NSViewRepresentable {
    var onSignedIn: ([HTTPCookie], [String]) -> Void
    var log: (String) -> Void = { _ in }

    /// Passes on any reply the page receives that carries a session key.
    static let hook = """
    (function () {
      function pass(t) {
        try { if (typeof t === "string" && t.indexOf("ssecurity") >= 0) window.webkit.messageHandlers.miprinter.postMessage(t); } catch (e) {}
      }
      var f = window.fetch;
      if (f) window.fetch = function () {
        return f.apply(this, arguments).then(function (r) { try { r.clone().text().then(pass); } catch (e) {} return r; });
      };
      var send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function () {
        this.addEventListener("load", function () { try { pass(this.responseText); } catch (e) {} });
        return send.apply(this, arguments);
      };
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator(onSignedIn, log) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.add(context.coordinator, name: "miprinter")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        web.load(URLRequest(url: XiaomiCloud.loginPage))
        log("opened the login page")
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.onSignedIn = onSignedIn
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "miprinter")
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onSignedIn: ([HTTPCookie], [String]) -> Void
        let log: (String) -> Void
        weak var web: WKWebView?
        private var captured = [String]()
        private var done = false

        init(_ onSignedIn: @escaping ([HTTPCookie], [String]) -> Void, _ log: @escaping (String) -> Void) {
            self.onSignedIn = onSignedIn
            self.log = log
        }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String, captured.count < 20 else { return }
            captured.append(text)
            log("the page received a sign-in reply")
        }

        /// Host and path only: queries carry one-time tickets.
        private func place(_ url: URL?) -> String {
            guard let url else { return "?" }
            return (url.host ?? "?") + url.path
        }

        private func finish(_ why: String) {
            guard !done, let store = web?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                guard let self, !self.done else { return }
                guard XiaomiCloud.signedIn(cookies) || self.captured.contains(where: { $0.contains("ssecurity") }) else {
                    self.log("\(why), but there is no sign-in yet")
                    return
                }
                self.done = true
                self.log("sign-in complete (\(why)); \(self.captured.count) replies captured")
                self.onSignedIn(cookies, self.captured)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame ?? true { log("going to \(place(action.request.url))") }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let url = webView.url
            log("loaded \(place(url))")
            if url?.host == XiaomiCloud.callbackHost {
                finish("handed over to the device service")
            } else if let path = url?.path, url?.host?.hasSuffix("xiaomi.com") == true, !path.contains("login"), !path.contains("identity") {
                // some sign-ins end on an account page instead of handing over
                finish("left the sign-in pages")
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(webView, error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(webView, error)
        }

        private func failed(_ webView: WKWebView, _ error: Error) {
            let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url
            log("could not load \(place(url)): \((error as NSError).code)")
            if url?.host == XiaomiCloud.callbackHost { finish("handed over to the device service") }
        }
    }
}

/// A short, secret-free record of the last sign-in, in ~/Library/Logs/PPPCompanion/signin.log.
enum SignInLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PPPCompanion/signin.log")

    static func start() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: url)
        write("PPPCompanion \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") sign-in")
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
