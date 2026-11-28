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
    }
}
