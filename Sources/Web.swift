import Foundation

/// Dates like "2026-12-27T19:00:00.000Z", with or without the fraction.
enum ISODate {
    // Kept, as making one takes far longer than reading a date, and a season has hundreds of matches. Feeds load side
    // by side, and these may not be used that way.
    private static let lock = NSLock()
    private static let plain = ISO8601DateFormatter()
    private static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func date(from text: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return withFraction.date(from: text) ?? plain.date(from: text)
    }
}

/// All feeds load through here. A feed that asks for fewer requests is left alone for a while.
enum Web {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
    private static let pauses = Pauses()

    static func data(for request: URLRequest) async throws -> Data {
        let host = request.url?.host ?? ""
        guard await !pauses.isPaused(host) else { throw URLError(.resourceUnavailable) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 || http.statusCode == 503 {
            let seconds = http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) } ?? 300
            await pauses.pause(host, for: min(max(seconds, 60), 3600))
        }
        if http.statusCode == 404 { throw URLError(.fileDoesNotExist) }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private actor Pauses {
        private var until: [String: Date] = [:]

        func isPaused(_ host: String) -> Bool { (until[host] ?? .distantPast) > Date() }
        func pause(_ host: String, for seconds: TimeInterval) { until[host] = Date().addingTimeInterval(seconds) }
    }
}
