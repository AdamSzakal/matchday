import AppKit
import Combine
import os
import SwiftUI
import UserNotifications

@main
@MainActor
enum Main {
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.mainMenu = editMenu
        app.run()
    }

    /// Never seen, as the app has no menus, but the shortcuts in text fields come from it.
    private static var editMenu: NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let menu = NSMenu(), item = NSMenuItem()
        item.submenu = edit
        menu.addItem(item)
        return menu
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let store = Store()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private let scoreView = ScoreView()
    /// What shows when there is no score: the next match or race, or the icon if the title is empty.
    private var idle: (title: String, image: NSImage?) = ("", nil)
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.setUp()
        Notifier.requestPermission()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            idle.image = icon
            button.image = idle.image
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self
        popover.contentSize = NSSize(width: RootView.width, height: RootView.height)

        store.objectWillChange
            .merge(with: CrestStore.shared.objectWillChange, store.turnChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.store.refreshNow() }
            .store(in: &cancellables)

        store.start()
        Updater.shared.start()
        Notifier.onUpdateTapped = { [weak self] in self?.showPopover() }
        updateTitle()

        // First launch: show the welcome.
        if store.isFirstLaunch {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.showPopover()
            }
        }
    }

    private func updateTitle() {
        guard let button = statusItem?.button else { return }
        if let match = store.menuBarMatch {
            let content = ScoreBug.content(match, among: store.menuBarMatches, layout: store.scoreLayout)
            scoreView.show(content, in: button)
            button.setAccessibilityLabel("\(match.fullScore), \(match.statusText)")
            return
        }
        let title = store.menuBarTitle
        if title != idle.title { idle = (title, title.isEmpty ? icon : ScoreBug.image(title)) }
        if button.image !== idle.image {
            scoreView.hide()
            button.image = idle.image
            button.setAccessibilityLabel(title.isEmpty ? nil : title)
        }
    }

    private var icon: NSImage? {
        let icon = NSImage(systemSymbolName: "sportscourt", accessibilityDescription: "Matchday")
        icon?.isTemplate = true
        return icon
    }

    /// A right click, or one with Control held down, goes to the next live match.
    @objc private func clicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            store.showNextInMenuBar()
        } else if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        // Open again already, if a click came while it faded out.
        guard !popover.isShown else { return }
        // SwiftUI would go on drawing the hidden views each time the store changes.
        popover.contentViewController = nil
        store.popoverClosed()
    }

    private func showPopover() {
        guard let button = statusItem?.button, !popover.isShown else { return }
        if popover.contentViewController == nil {
            popover.contentViewController = NSHostingController(rootView: RootView(store: store))
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        store.popoverOpened()
    }
}

enum Notifier {
    static let updatePrefix = "update-"
    /// Runs when the user clicks the notification about a new version.
    @MainActor static var onUpdateTapped: (() -> Void)?

    private static let presenter = NotificationPresenter()
    /// To read: /usr/bin/log show --last 1h --predicate 'category == "alerts"'
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "alerts")

    static func setUp() {
        UNUserNotificationCenter.current().delegate = presenter
    }

    /// True if the user, or macOS, has turned Matchday's notifications off.
    static func isBlocked() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// macOS only asks the user the first time.
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func send(id: String, title: String, body: String, image: Data?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let image = image, let attachment = attachment(image) { content.attachments = [attachment] }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            log.notice("\(title, privacy: .public), \(body, privacy: .public): \(error?.localizedDescription ?? "sent", privacy: .public)")
            // Better without the picture than not at all.
            if error != nil, image != nil { send(id: id, title: title, body: body, image: nil) }
        }
    }

    /// macOS shows it at the right of the banner, and takes over the file once the notification is sent.
    private static func attachment(_ png: Data) -> UNNotificationAttachment? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        do {
            try png.write(to: file)
            return try UNNotificationAttachment(identifier: "crests", url: file)
        } catch {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
    }
}

/// Shows banners even while the popover is open.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.identifier.hasPrefix(Notifier.updatePrefix) {
            Task { @MainActor in Notifier.onUpdateTapped?() }
        }
        completionHandler()
    }
}
