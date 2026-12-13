import AppKit
import ServiceManagement
import SwiftUI

/// Menu bar item showing the next event of all calendars; clicking it opens the merged agenda.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = CalendarStore()
    private var timer: Timer?
    private var iconDay = 0
    private var iconShowsExpired = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = StatusIcon.image(for: Date())
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        let host = NSHostingController(rootView: AgendaView(store: store, onClose: { [weak self] in self?.popover.close() }))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient

        NSApp.mainMenu = Self.editMenu()
        store.onReload = { [weak self] in self?.updateTitle() }
        store.requestAccess()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.updateTitle() }
        enableLaunchAtLoginOnFirstRun()
    }

    /// Main menu with an Edit menu only, so text fields get ⌘C, ⌘V, ⌘X, ⌘A and ⌘Z.
    private static func editMenu() -> NSMenu {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        return main
    }

    private func enableLaunchAtLoginOnFirstRun() {
        let key = "didSetUpLaunchAtLogin"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        try? SMAppService.mainApp.register()
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        let day = Calendar.current.component(.day, from: Date())
        let expired = store.outlookWeb.state == .needsSignIn
        if day != iconDay || expired != iconShowsExpired {
            iconDay = day
            iconShowsExpired = expired
            button.image = StatusIcon.image(for: Date(), badge: expired ? .systemOrange : nil)
        }
        let title = store.menuBarTitle()
        button.title = title.map { " " + $0 } ?? ""
        button.toolTip = [expired ? "Outlook sign-in expired" : nil, title].compactMap { $0 }.joined(separator: "\n")
        if button.toolTip?.isEmpty == true { button.toolTip = "CalTray" }
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        store.goToToday()
        store.showingOutlookSettings = false
        store.reload()
        store.outlookWeb.checkIfStale()
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }
}
