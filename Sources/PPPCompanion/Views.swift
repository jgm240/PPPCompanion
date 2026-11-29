import AppKit
import PPPCompanionCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: PrinterModel
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            paper
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(28)
            Divider()
            Sidebar()
                .frame(width: 270)
        }
        .frame(minWidth: 640, minHeight: 520)
        .onPasteCommand(of: [.fileURL, .png, .tiff]) { _ in model.paste() }
        .sheet(isPresented: $model.showPluginFetch) {
            CloudTokenView(onPick: { _ in }, fetchPlugin: true)
        }
    }

    private var paper: some View {
        VStack(spacing: 10) {
            ZStack {
                Rectangle().fill(.white)
                if let img = model.preview {
                    Image(decorative: img, scale: 2).resizable().aspectRatio(contentMode: .fit)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40)).foregroundStyle(.secondary)
                        Text("Drop a photo here").font(.headline).foregroundStyle(.secondary)
                        Button("Choose Photo…") { model.chooseFile() }
                    }
                    .foregroundStyle(.gray)
                }
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .frame(maxWidth: 360, maxHeight: 540)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(dropping ? Color.accentColor : .clear, lineWidth: 3))
            .onDrop(of: [.fileURL, .image], isTargeted: $dropping, perform: drop)
            Text(model.photoName.isEmpty ? "2 × 3 in sticky-backed ZINK paper" : model.photoName)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first else { return false }
        if p.canLoadObject(ofClass: URL.self) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.open(url) } }
            }
            return true
        }
        p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            if let data { Task { @MainActor in model.open(data: data, name: p.suggestedName ?? "Dropped photo") } }
        }
        return true
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: PrinterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Make", selection: $model.maker) {
                Label("Photo", systemImage: "photo").tag(PrinterModel.Maker.photo)
                Label("Photo frame", systemImage: "camera.filters").tag(PrinterModel.Maker.frame)
                Label("Label", systemImage: "tag").tag(PrinterModel.Maker.label)
                Label("QR sticker", systemImage: "qrcode").tag(PrinterModel.Maker.qr)
                Label("Business card", systemImage: "person.text.rectangle").tag(PrinterModel.Maker.card)
                Label("Custom trading card", systemImage: "rectangle.stack.badge.plus").tag(PrinterModel.Maker.monster)
            }
            .pickerStyle(.menu)
            .labelsHidden()

            GroupBox { MakeControls().padding(4) }

            Button {
                model.print()
            } label: {
                Label("Print", systemImage: "printer.fill").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("p")
            .disabled(!model.canPrint)

            Button {
                model.print(force: true)
            } label: {
                Label("Force Print", systemImage: "exclamationmark.triangle").frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .disabled(!model.canForcePrint)
            .help("Try to print even when the printer reports busy — keeps retrying and clears a stuck job")

            if let p = model.progress {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: p.fraction)
                    Text(p.text).font(.callout)
                }
            }
            if !model.message.isEmpty {
                Text(model.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            Spacer()
            PrinterBox()
        }
        .padding(16)
    }
}

struct MakeControls: View {
    @EnvironmentObject var model: PrinterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.maker {
            case .photo:
                HStack {
                    Button("Choose Photo…") { model.chooseFile() }.keyboardShortcut("o")
                    Button("Screenshot…") { model.captureScreenshot() }
                }
                fitPicker
            case .frame:
                Picker("Style", selection: $model.frame) {
                    Text("None").tag(PrinterModel.FrameStyle.none)
                    Text("Instant Film").tag(PrinterModel.FrameStyle.instantFilm)
                    Text("Film strip").tag(PrinterModel.FrameStyle.film)
                }.labelsHidden()
                if model.frame == .instantFilm {
                    TextField("Caption", text: $model.caption)
                }
                Button("Choose Photo…") { model.chooseFile() }
            case .label:
                TextField("Label text", text: $model.labelText, axis: .vertical).lineLimit(2...4)
                Toggle("Rounded box", isOn: $model.labelBoxed)
            case .qr:
                TextField("Link or text", text: $model.qrText, axis: .vertical).lineLimit(1...3)
                TextField("Caption (optional)", text: $model.qrCaption)
            case .card:
                HStack {
                    TextField("GitHub username", text: $model.cardUser).onSubmit { model.fetchCard() }
                    Button("Fetch") { model.fetchCard() }.disabled(model.cardUser.isEmpty || model.fetching)
                }
                Toggle("Dark card", isOn: Binding(get: { model.cardDark }, set: { model.setCardDark($0) }))
                if model.fetching { ProgressView().controlSize(.small) }
            case .monster:
                monsterForm
            }

            Divider()
            HStack {
                Text("Turn").foregroundStyle(.secondary)
                Spacer()
                Button { model.turns = (model.turns + 3) % 4 } label: { Image(systemName: "rotate.left") }.help("Turn left")
                Button { model.turns = (model.turns + 1) % 4 } label: { Image(systemName: "rotate.right") }.help("Turn right")
            }
            Stepper(value: $model.copies, in: 1...10) { Text(model.copies == 1 ? "1 copy" : "\(model.copies) copies") }
        }
    }

    private var fitPicker: some View {
        Picker("Fit", selection: $model.fit) {
            ForEach(PhotoFit.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
    }

    private var monsterColor: Binding<Color> {
        Binding(get: { Color(red: model.monster.color.r, green: model.monster.color.g, blue: model.monster.color.b) },
                set: { newValue in
                    let c = NSColor(newValue).usingColorSpace(.sRGB) ?? .systemRed
                    model.monster.color = (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
                })
    }

    @ViewBuilder private var monsterForm: some View {
        TextField("Name", text: $model.monster.name)
        HStack {
            TextField("Element", text: $model.monster.element)
            Stepper("HP \(model.monster.hp)", value: $model.monster.hp, in: 10...990, step: 10).fixedSize()
        }
        HStack {
            ColorPicker("Colour", selection: monsterColor, supportsOpacity: false).labelsHidden()
            Picker("Pattern", selection: $model.monster.pattern) {
                ForEach(Designs.Monster.Pattern.allCases) { Text($0.label).tag($0) }
            }.labelsHidden()
            Button("Art…") { model.chooseMonsterArt() }
        }
        Divider()
        Text("Abilities").font(.caption).foregroundStyle(.secondary)
        ForEach($model.monster.abilities) { $a in
            VStack(spacing: 4) {
                HStack {
                    TextField("Ability", text: $a.name)
                    TextField("Dmg", text: $a.damage).frame(width: 52)
                    Button { model.removeAbility(a.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
                TextField("Effect (optional)", text: $a.text).font(.caption)
            }
        }
        if model.monster.abilities.count < 3 {
            Button { model.addAbility() } label: { Label("Add ability", systemImage: "plus") }.buttonStyle(.borderless)
        }
        Divider()
        TextField("Flavour text", text: $model.monster.flavor)
        Stepper("Rarity: \(String(repeating: "★", count: model.monster.rarity))", value: $model.monster.rarity, in: 0...5)
    }
}

struct PrinterBox: View {
    @EnvironmentObject var model: PrinterModel

    var body: some View {
        GroupBox("Printer") {
            VStack(alignment: .leading, spacing: 8) {
                if model.hasAddress {
                    HStack(spacing: 6) {
                        Circle().fill(dotColor).frame(width: 8, height: 8)
                        Text(model.printerName.isEmpty ? model.address : model.printerName).font(.headline).lineLimit(1)
                    }
                    Text(connectionWords).font(.caption).foregroundStyle(.secondary)
                    if let s = model.status {
                        if let b = s.battery {
                            HStack {
                                Image(systemName: batteryIcon(b)).foregroundStyle(b <= 15 ? .red : .primary)
                                Text("\(b)%")
                            }
                        }
                        Text(s.stateWords).foregroundStyle(s.readyToPrint || s.isPrinting ? Color.secondary : Color.orange)
                    }
                    if !model.firmware.isEmpty {
                        Text("Firmware \(model.firmware)").font(.caption).foregroundStyle(.secondary)
                    }
                    if model.wantsConnection {
                        Button { model.disconnect() } label: { Label("Disconnect", systemImage: "link").frame(maxWidth: .infinity) }
                    } else {
                        Button { model.connect() } label: { Label("Connect", systemImage: "link").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy)
                    }
                    HStack {
                        Button("Check") { model.check() }.disabled(model.busy || !model.hasToken || model.connection == .connecting)
                        SettingsLink { Text("Change…") }
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([ConnectLog.url]) } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                        .help("Show the Connect log")
                    }
                } else {
                    Text("No printer yet").foregroundStyle(.secondary)
                    SettingsLink { Text("Set Up Printer…") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private var dotColor: Color {
        switch model.connection {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .secondary.opacity(0.5)
        }
    }

    private var connectionWords: String {
        switch model.connection {
        case .connected: return "Connected, keeping the link open"
        case .connecting: return model.wantsConnection ? "Connecting, will keep trying…" : "Connecting…"
        case .disconnected: return "Not connected"
        }
    }

    private func batteryIcon(_ b: Int) -> String {
        switch b {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

struct SetupView: View {
    @EnvironmentObject var model: PrinterModel
    @StateObject private var search = NearbySearch()
    @State private var paired = [BluetoothDevice]()
    @State private var address = ""
    @State private var name = ""
    @State private var token = ""
    @State private var error = ""
    @State private var askCloud = false
    @State private var cloudNote = ""
    @State private var revealToken = false

    var body: some View {
        Form {
            Section {
                Text("Switch the printer on. If it is not in the list, press Search, or pair it first in System Settings ▸ Bluetooth.")
                    .font(.callout).foregroundStyle(.secondary)
                List(selection: Binding(get: { address.isEmpty ? nil : address }, set: { pick($0) })) {
                    if !paired.isEmpty {
                        Section("Paired with this Mac") { rows(paired) }
                    }
                    if !search.found.isEmpty {
                        Section("Nearby") { rows(search.found.filter { d in !paired.contains { $0.address == d.address } }) }
                    }
                }
                .frame(minHeight: 150)
                HStack {
                    Button(search.searching ? "Searching…" : "Search Nearby") { search.start() }.disabled(search.searching)
                    if search.searching { ProgressView().controlSize(.small) }
                }
            } header: {
                Text("Printer")
            }
            Section {
                TextField("Bluetooth address", text: $address, prompt: Text("AA:BB:CC:DD:EE:FF"))
                HStack {
                    Group {
                        if revealToken {
                            TextField("Token", text: $token, prompt: Text("24 hex characters (optional for Connect)"))
                                .font(.system(.body, design: .monospaced))
                        } else {
                            SecureField("Token", text: $token, prompt: Text("24 hex characters (optional for Connect)"))
                        }
                    }
                    Button { revealToken.toggle() } label: {
                        Image(systemName: revealToken ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealToken ? "Hide the token" : "Reveal the token")
                }
                if let verdict = tokenVerdict(token) {
                    Label(verdict.text, systemImage: verdict.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(verdict.ok ? .green : .orange).font(.callout)
                }
                HStack {
                    Text("The token is the printer's own key, set by Mi Home. It is kept in your keychain.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Get from Xiaomi Account…") { askCloud = true }
                }
                if !cloudNote.isEmpty {
                    Label(cloudNote, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                }
            } header: {
                Text("Connection")
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 560)
        .onAppear {
            paired = pairedDevices()
            address = model.address
            name = model.printerName
            token = model.token
        }
        .onDisappear { search.stop() }
        .sheet(isPresented: $askCloud) {
            CloudTokenView { d in
                token = d.token
                if (try? parseAddress(d.mac)) != nil { address = d.mac }
                if !d.name.isEmpty { name = d.name }
                cloudNote = "Got the token for “\(d.name.isEmpty ? d.model : d.name)”. Press Save."
            }
        }
    }

    /// A plain-words judgement of the token field, or nil when empty and untouched.
    private func tokenVerdict(_ raw: String) -> (text: String, ok: Bool)? {
        let t = raw.filter { !$0.isWhitespace }.lowercased()
        if t.isEmpty { return ("Empty — no token. The printer will not answer.", false) }
        guard t.allSatisfy(\.isHexDigit) else { return ("Has non-hex characters — a token is 0–9 and a–f only.", false) }
        if t.count % 2 != 0 { return ("Odd length (\(t.count)) — a token has an even number of hex characters.", false) }
        if let first = t.first, t.allSatisfy({ $0 == first }) {
            return ("All “\(first)” — a placeholder, not a real token. The printer will not answer.", false)
        }
        if t.count != 24 { return ("\(t.count) hex characters — this printer's token is normally 24.", false) }
        return ("Looks like a real 24-character token.", true)
    }

    private func rows(_ list: [BluetoothDevice]) -> some View {
        ForEach(list) { d in
            VStack(alignment: .leading) {
                Text(d.name.isEmpty ? "(no name)" : d.name).fontWeight(d.looksLikePrinter ? .semibold : .regular)
                Text(d.address).font(.caption).foregroundStyle(.secondary)
            }
            .tag(d.address)
        }
    }

    private func pick(_ a: String?) {
        guard let a else { return }
        address = a
        name = (paired + search.found).first { $0.address == a }?.name ?? ""
    }

    private func save() {
        do {
            let known = (paired + search.found).first { $0.address == normalAddress(address) }?.name
            try model.saveSetup(address: address, name: known ?? name, token: token)
            error = ""
            NSApp.keyWindow?.close()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
