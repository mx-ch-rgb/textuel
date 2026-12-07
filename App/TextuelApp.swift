import SwiftUI
import AppKit
import UI

/// Textuel — le courrier qui ne contient que du texte.
@main
struct TextuelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.make(arguments: CommandLine.arguments)

    var body: some Scene {
        Window("Textuel", id: "main") {
            TextuelRootView(model: model)
                .frame(minWidth: 960, minHeight: 600)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1320, height: 820)
        .commands { TextuelCommands(model: model) }

        Settings {
            PreferencesView(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task { @MainActor in
            // Efface les corps gardés en mémoire et ferme les connexions.
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
