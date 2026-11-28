import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: PrinterModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Photos opened from Finder ("Open With" or dropped on the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        MainActor.assumeIsolated { model?.open(url) }
    }
}

@main
struct PPPCompanionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = PrinterModel()

    var body: some Scene {
        Window("PPPCompanion", id: "main") {
            ContentView()
                .environmentObject(model)
                .onAppear {
                    delegate.model = model
                    model.check()
                }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Photo…") { model.chooseFile() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .printItem) {
                Button("Print Photo") { model.print() }.keyboardShortcut("p").disabled(!model.canPrint)
                Button("Force Print (ignore busy)") { model.print(force: true) }
                    .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!model.canForcePrint)
            }
            CommandMenu("Debug") {
                Button("Download Printer Plugin…") { model.showPluginFetch = true }
            }
        }

        Settings {
            SetupView().environmentObject(model)
        }

        MenuBarExtra {
            MenuBarView().environmentObject(model)
        } label: {
            // glanceable: printer icon, plus battery % when the printer has reported it
            if let b = model.status?.battery {
                Label("\(b)%", systemImage: "printer")
            } else {
                Image(systemName: "printer")
            }
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var model: PrinterModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.printerName.isEmpty ? "PPPCompanion" : model.printerName)
        Text(model.menuLine)
        Divider()
        Button("Open PPPCompanion") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        Button("Screenshot → Print") { model.captureScreenshot(thenPrint: true) }
            .disabled(!model.isSetUp)
        Button("Check Printer") { model.check() }.disabled(!model.hasToken)
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }
}
