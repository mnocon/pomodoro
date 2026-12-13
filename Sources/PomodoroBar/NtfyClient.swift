import Foundation
import PomodoroCore

/// Fire-and-forget HTTP client for publishing break-end alerts to ntfy.
/// Auto-generates `~/Library/Application Support/PomodoroBar/ntfy.json` on first launch.
final class NtfyClient {
    private let configURL: URL
    private let session: URLSession

    init(
        configURL: URL = JSONSessionStore.supportDirectory().appendingPathComponent(NtfyConfig.fileName),
        timeout: TimeInterval = 5
    ) {
        self.configURL = configURL
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = timeout
        sessionConfig.timeoutIntervalForResource = timeout
        sessionConfig.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.session = URLSession(configuration: sessionConfig)

        // Ensure ntfy.json is created with a random topic on first launch.
        if let config = NtfyConfig.loadOrCreate(at: configURL), let url = config.publishURL {
            NSLog("PomodoroBar ntfy configured: %@", url.absoluteString)
        } else {
            NSLog("PomodoroBar ntfy config at %@ could not be loaded.", configURL.path)
        }
    }

    func send(_ notification: NtfyNotification) {
        guard let config = NtfyConfig.loadOrCreate(at: configURL),
              config.enabled,
              let url = config.publishURL else {
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(notification.title, forHTTPHeaderField: "Title")
        request.setValue(String(notification.priority), forHTTPHeaderField: "Priority")
        if !notification.tags.isEmpty {
            request.setValue(notification.tags.joined(separator: ","), forHTTPHeaderField: "Tags")
        }
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(notification.message.utf8)

        let task = session.dataTask(with: request) { _, response, error in
            if let error {
                NSLog("PomodoroBar ntfy send failed: %@", error.localizedDescription)
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                NSLog("PomodoroBar ntfy returned HTTP %d", http.statusCode)
            }
        }
        task.resume()
    }
}
