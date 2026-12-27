import Foundation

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
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private actor Pauses {
        private var until: [String: Date] = [:]

        func isPaused(_ host: String) -> Bool { (until[host] ?? .distantPast) > Date() }
        func pause(_ host: String, for seconds: TimeInterval) { until[host] = Date().addingTimeInterval(seconds) }
    }
}
