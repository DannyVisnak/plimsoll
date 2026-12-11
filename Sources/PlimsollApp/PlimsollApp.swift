import AppKit
import SwiftUI

@main
@MainActor
struct PlimsollApp: App {
    @NSApplicationDelegateAdaptor(PlimsollDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: delegate.model, delegate: delegate)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class PlimsollDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var setupWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var doctorWindow: NSWindow?
    private let settings = SettingsNavigation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !model.setupCompleted { showSetup() }
        Task {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.readLoginStatus()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.operation == nil && !model.automation.isApplying ? .terminateNow : .terminateCancel
    }

    func showSetup() {
        if let setupWindow, setupWindow.isVisible {
            show(setupWindow)
            return
        }
        let window = makeWindow(
            title: "Plimsoll",
            root: SetupView(model: model, delegate: self),
            resizable: false
        )
        setupWindow = window
        show(window)
    }

    func closeSetup() { setupWindow?.close() }

    func showSettings(_ tab: SettingsNavigation.Tab) {
        settings.tab = tab
        if settingsWindow == nil {
            settingsWindow = makeWindow(title: "Settings…", root: SettingsView(model: model, navigation: settings, delegate: self))
        }
        if let settingsWindow { show(settingsWindow) }
    }

    func showDoctor() {
        if doctorWindow == nil {
            doctorWindow = makeWindow(title: "Run Doctor…", root: DoctorView(model: model))
        }
        if let doctorWindow { show(doctorWindow) }
        Task { await model.runDoctor() }
    }

    func confirmRestore(quit: Bool) {
        guard let approval = model.restoreConfirmation else { return }
        let prior = approval.originalLimit
        let dialog = NSAlert()
        dialog.messageText = "Put back your previous setting?"
        dialog.informativeText = quit
            ? "Before Plimsoll changed anything, your charge limit was \(prior)%. Plimsoll will set it back, check it with macOS, then quit. If you changed the limit yourself in System Settings since then, your setting is kept."
            : "Before Plimsoll changed anything, your charge limit was \(prior)%. Plimsoll will set it back. If you changed the limit yourself in System Settings since then, Plimsoll leaves your setting alone."
        dialog.addButton(withTitle: quit ? "Restore and Quit" : "Restore")
        dialog.addButton(withTitle: "Cancel")
        present(dialog) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            Task {
                let restored = await self.model.restore(approval)
                if restored, quit {
                    let result = NSAlert()
                    result.messageText = "Restored. macOS reports \(prior)% in both places Plimsoll checks."
                    result.addButton(withTitle: "Quit")
                    self.present(result) { response in
                        if response == .alertFirstButtonReturn { NSApp.terminate(nil) }
                    }
                }
            }
        }
    }

    func confirmRemove() {
        guard let approval = model.removalConfirmation else { return }
        let dialog = NSAlert()
        dialog.messageText = "Remove Plimsoll from this Mac?"
        var steps: [String] = []
        if let prior = approval.originalLimit {
            steps.append("Put back the charge limit you had before (\(prior)%), unless you changed it yourself since.")
            steps.append("Check that macOS reports it.")
        }
        steps.append("Remove its settings and its saved record.")
        steps.append("Quit. Then drag Plimsoll from Applications to the Trash.")
        let numbered = steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        dialog.informativeText = "Plimsoll will:\n\(numbered)\n\nIf you delete the app without doing this, your last limit stays on. You can change it in System Settings > Battery."
        dialog.addButton(withTitle: "Cancel")
        dialog.addButton(withTitle: "Remove")
        present(dialog) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            Task {
                if await self.model.remove(approval) {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func saveDoctor() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Plimsoll Doctor Report.txt"
        if let window = settingsWindow, window.isKeyWindow {
            panel.beginSheetModal(for: window) { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.writeDoctor(to: url)
            }
        } else {
            panel.begin { [weak self] response in
                guard response == .OK, let url = panel.url else { return }
                self?.writeDoctor(to: url)
            }
        }
    }

    private func writeDoctor(to url: URL) {
        Task {
            await model.saveDoctor(to: url)
        }
    }

    func confirmQuit() {
        guard model.operation == nil else { return }
        guard model.shouldConfirmQuit, let limit = model.status?.statusLimitForQuit else {
            NSApp.terminate(nil)
            return
        }
        let dialog = NSAlert()
        dialog.messageText = "Quit Plimsoll?"
        dialog.informativeText = "Your \(limit)% charge limit stays on after Plimsoll quits, because it is a macOS setting. Plimsoll doesn’t watch the battery while it’s closed. To put back your previous setting, choose Restore and Quit."
        if !model.canRestore {
            dialog.informativeText = "Your \(limit)% charge limit stays on after Plimsoll quits, because it is a macOS setting."
        }
        dialog.showsSuppressionButton = true
        dialog.suppressionButton?.title = "Don’t show this again"
        dialog.addButton(withTitle: "Quit")
        if model.canRestore { dialog.addButton(withTitle: "Restore and Quit") }
        present(dialog) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.model.setSkipQuitConfirmation(dialog.suppressionButton?.state == .on)
                NSApp.terminate(nil)
            case .alertSecondButtonReturn:
                self.confirmRestore(quit: true)
            default:
                break
            }
        }
    }

    private func present(_ dialog: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        for window in [setupWindow, settingsWindow, doctorWindow] {
            if let window, window.isKeyWindow {
                dialog.beginSheetModal(for: window, completionHandler: completion)
                return
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        completion(dialog.runModal())
    }

    private func makeWindow<Content: View>(title: String, root: Content, resizable: Bool = true) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = title
        window.isReleasedWhenClosed = false
        window.styleMask = resizable ? [.titled, .closable, .resizable] : [.titled, .closable]
        window.center()
        return window
    }

    private func show(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
