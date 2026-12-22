import AppKit
import GubuCore
import GubuUI

/// Application lifecycle.
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    /// Handed over while the app still starts, before there is a window.
    private var urlsToOpen: [URL] = []
    #if DEBUG
    private var testingBridge: TestingBridge?
    #endif

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        ModalAlertPlacement.install()
        #if DEBUG
        let isTesting = ProcessInfo.processInfo.environment["GUBU_TESTING"] == "1"
        // Test runs use an accessory app on a virtual display: no Dock icon,
        // no menu bar and, crucially, no activation stealing focus from the
        // person using the Mac.
        NSApp.setActivationPolicy(isTesting ? .accessory : .regular)
        #else
        NSApp.setActivationPolicy(.regular)
        #endif

        // Asked before the main window stores anything.
        let stored = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        let isFirstLaunch = Welcome.isFirstLaunch(stored: stored)

        let controller = MainWindowController()
        mainWindowController = controller

        NSApp.mainMenu = MenuBuilder.build(target: controller)
        controller.rebuildThemeMenu()
        controller.applyShortcuts()

        controller.showWindow(nil)

        #if DEBUG
        if isTesting {
            controller.window?.orderFront(nil)
            testingBridge = TestingBridge(controller: controller)
            ScriptedDialogAnswers.log("[firstLaunch] \(isFirstLaunch)")
        } else {
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            controller.showWelcomeIfNeeded(isFirstLaunch: isFirstLaunch)
        }
        #else
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.showWelcomeIfNeeded(isFirstLaunch: isFirstLaunch)
        #endif

        if !urlsToOpen.isEmpty { controller.openFromOutside(urlsToOpen) }
        urlsToOpen = []
    }

    /// Open With ▸ Gubu in Finder, files dropped on the Dock icon, or
    /// `open -a Gubu` in a terminal.
    public func application(_ application: NSApplication, open urls: [URL]) {
        guard let mainWindowController else {
            urlsToOpen += urls
            return
        }
        mainWindowController.openFromOutside(urls)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard mainWindowController?.confirmUnsavedComparisons() ?? true else { return .terminateCancel }
        return QuitGuard.mayQuitNow() ? .terminateNow : .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        mainWindowController?.saveWindowState()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            mainWindowController?.showWindow(nil)
        }
        return true
    }
}
