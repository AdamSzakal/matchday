import AppKit
import Combine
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
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = Store()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var icon: NSImage?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Notifier.setUp()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            icon = NSImage(systemSymbolName: "soccerball", accessibilityDescription: "Matchday")
                ?? NSImage(systemSymbolName: "sportscourt", accessibilityDescription: "Matchday")
            icon?.isTemplate = true
            button.image = icon
            button.imagePosition = .imageLeading
            let size = NSFont.menuBarFont(ofSize: 0).pointSize
            button.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        statusItem = item

        popover.behavior = .transient
        popover.contentSize = NSSize(width: RootView.width, height: RootView.height)
        popover.contentViewController = NSHostingController(rootView: RootView(store: store))

        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.store.refreshNow() }
            .store(in: &cancellables)

        store.start()
        updateTitle()

        // First launch: show the teams that are followed from the start.
        if store.isFirstLaunch {
            Notifier.requestPermission()
            store.page = .teams
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.showPopover()
            }
        }
    }

    private func updateTitle() {
        guard let button = statusItem?.button else { return }
        let title = store.menuBarTitle
        let image = store.menuBarShowsScore ? nil : icon
        if button.image !== image { button.image = image }
        let text = title.isEmpty || image == nil ? title : " " + title
        if button.title != text { button.title = text }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem?.button, !popover.isShown else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        store.popoverOpened()
    }
}

enum Notifier {
    private static let presenter = NotificationPresenter()

    static func setUp() {
        UNUserNotificationCenter.current().delegate = presenter
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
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
}
