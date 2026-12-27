import Foundation
import ServiceManagement

/// Opens the app at login. macOS 12 lacks SMAppService, so a launch agent does the job there.
enum LoginItem {
    static var isEnabled: Bool {
        if #available(macOS 13, *), SMAppService.mainApp.status == .enabled { return true }
        // Also checked on newer systems, as the agent stays when macOS 12 is upgraded.
        return FileManager.default.fileExists(atPath: agentFile.path)
    }

    static func enable() throws {
        if #available(macOS 13, *) {
            try SMAppService.mainApp.register()
        } else {
            try installAgent()
        }
    }

    static func disable() throws {
        if #available(macOS 13, *), SMAppService.mainApp.status == .enabled {
            try SMAppService.mainApp.unregister()
        }
        if FileManager.default.fileExists(atPath: agentFile.path) {
            try FileManager.default.removeItem(at: agentFile)
        }
    }

    private static let label = (Bundle.main.bundleIdentifier ?? "local.matchday.menubar") + ".login"

    private static var agentFile: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// macOS reads the file at the next login.
    static func installAgent() throws {
        let agent: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", Bundle.main.bundlePath],
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
        try FileManager.default.createDirectory(
            at: agentFile.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: agentFile, options: .atomic)
    }
}
