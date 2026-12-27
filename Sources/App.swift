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
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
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
        popover.delegate = self
        popover.contentSize = NSSize(width: RootView.width, height: RootView.height)
        popover.contentViewController = NSHostingController(rootView: RootView(store: store))

        store.objectWillChange
            .merge(with: CrestStore.shared.objectWillChange)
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
        if let match = store.menuBarMatch {
            button.image = nil
            button.attributedTitle = scoreTitle(match, font: button.font ?? .menuBarFont(ofSize: 0))
            button.setAccessibilityLabel("\(match.fullScore), \(match.statusText)")
            return
        }
        if button.image !== icon {
            button.image = icon
            button.setAccessibilityLabel(nil)
        }
        let title = store.menuBarTitle
        let text = title.isEmpty ? "" : " " + title
        if button.title != text { button.title = text }
    }

    /// Home crest, score, away crest.
    private func scoreTitle(_ match: Match, font: NSFont) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let title = NSMutableAttributedString(attributedString: crest(match.home.team, attributes, font))
        let score = "  \(match.home.score ?? 0)–\(match.away.score ?? 0)  "
        title.append(NSAttributedString(string: score, attributes: attributes))
        title.append(crest(match.away.team, attributes, font))
        return title
    }

    /// The team's abbreviation if it has no crest, or until the crest has loaded.
    private func crest(
        _ team: Team,
        _ attributes: [NSAttributedString.Key: Any],
        _ font: NSFont
    ) -> NSAttributedString {
        CrestStore.shared.load(team.logo)
        guard let url = team.logo, let image = CrestStore.shared.images[url],
              image.size.width > 0, image.size.height > 0 else {
            return NSAttributedString(string: team.abbreviation, attributes: attributes)
        }
        let side: CGFloat = 16
        let scale = side / max(image.size.width, image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let attachment = NSTextAttachment()
        attachment.image = image
        // Centered on the digits.
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - size.height) / 2, width: size.width, height: size.height)
        return NSAttributedString(attachment: attachment)
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    func popoverDidClose(_ notification: Notification) { store.popoverClosed() }

    private func showPopover() {
        guard let button = statusItem?.button, !popover.isShown else { return }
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

    static func setUp() {
        UNUserNotificationCenter.current().delegate = presenter
    }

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
        UNUserNotificationCenter.current().add(request)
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
