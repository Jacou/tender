import Foundation
import UserNotifications

/// "Pause for …" on a camera's notification: Frigate's own pause for that camera, the command
/// its camera menu sends (`<camera>/notifications/suspend`). The app does it in the background,
/// without opening: it signs in to the server as it does when connecting, sends the command over
/// Frigate's websocket and waits for Frigate's answer, then tells how it went in a quiet
/// notification. Frigate takes the command only from admins, so only their notifications offer it
/// (`PushShared.Subscription.canPause`).
enum NotificationPause {
    private static let prefix = "pause-"

    struct Target {
        var serverID: UUID
        var camera: String

        /// From the notification the service extension made.
        init?(_ info: [AnyHashable: Any]) {
            guard let server = (info["server"] as? String).flatMap(UUID.init(uuidString:)),
                  let camera = info["camera"] as? String, !camera.isEmpty else { return nil }
            serverID = server
            self.camera = camera
        }
    }

    enum Failure: LocalizedError {
        case noServer, noAnswer

        var errorDescription: String? {
            switch self {
            case .noServer: return L("The server is no longer in Tender.")
            case .noAnswer: return L("Frigate did not confirm the pause.")
            }
        }
    }

    /// The actions, once at launch: the extension only names the category.
    static func registerCategory() {
        let actions = PushShared.pauseMinutes.map { minutes in
            UNNotificationAction(identifier: prefix + String(minutes), title: title(minutes), options: [],
                                 icon: UNNotificationActionIcon(systemImageName: "bell.slash"))
        }
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: PushShared.pauseCategory, actions: actions, intentIdentifiers: [], options: []),
        ])
    }

    private static func title(_ minutes: Int) -> String {
        switch minutes {
        case 30: return L("Pause for 30 minutes")
        case 60: return L("Pause for 1 hour")
        default: return L("Pause for 8 hours")
        }
    }

    static func minutes(action: String) -> Int? {
        action.hasPrefix(prefix) ? Int(action.dropFirst(prefix.count)) : nil
    }

    @MainActor
    static func perform(_ target: Target, minutes: Int) async {
        let subs = PushShared.load()
        let sub = subs.first { $0.serverID == target.serverID }
        let content = UNMutableNotificationContent()
        content.title = sub?.cameraNames?[target.camera] ?? FrigateNames.pretty(target.camera)
        if subs.count > 1, let sub { content.subtitle = sub.serverName }
        content.threadIdentifier = target.serverID.uuidString + "/" + target.camera
        do {
            let until = try await send(target, minutes: minutes)
            content.body = L("Notifications paused until \(FrigateFormat.time(until))")
        } catch {
            content.body = L("Notifications could not be paused: \(error.localizedDescription)")
        }
        // One per camera: pausing again replaces it.
        let id = "pause/" + target.serverID.uuidString + "/" + target.camera
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// Through the first of the server's addresses that works. Returns until when Frigate pauses.
    private static func send(_ target: Target, minutes: Int) async throws -> Date {
        guard let data = UserDefaults.standard.data(forKey: "servers"),
              let servers = try? JSONDecoder().decode([ServerConfig].self, from: data),
              let server = servers.first(where: { $0.id == target.serverID }) else { throw Failure.noServer }
        // The client certificates and proxy headers, also when the app was only started for this.
        ClientCertificate.update(servers: servers)
        let urls = ([server.url] + [server.remoteURL].compactMap { $0 }).compactMap(ServerConfig.normalizedURL)
        var lastError: Error = FrigateError.invalidURL
        for url in urls {
            do {
                return try await send(target, minutes: minutes, url: url, server: server)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func send(_ target: Target, minutes: Int, url: URL, server: ServerConfig) async throws -> Date {
        let client = FrigateClient(baseURL: url)
        _ = try await ServerConnection.authenticate(client: client, server: server, password: server.password)
        let socket = client.session.webSocketTask(with: client.socketURL("ws"))
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let topic = target.camera + "/notifications/suspend"
        let command = try JSONSerialization.data(withJSONObject: ["topic": topic, "payload": String(minutes), "retain": false])
        try await socket.send(.string(String(decoding: command, as: UTF8.self)))

        // Frigate answers with the camera's new pause time. Without that answer (a viewer, or the
        // camera's notifications are off in Frigate) nothing was paused.
        let sent = Date()
        return try await withThrowingTaskGroup(of: Date.self) { group in
            group.addTask {
                while true {
                    guard case .string(let text) = try await socket.receive(),
                          let message = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                          message["topic"] as? String == target.camera + "/notifications/suspended",
                          let until = (message["payload"] as? String).flatMap(Double.init) ?? (message["payload"] as? Double),
                          until > sent.timeIntervalSince1970 else { continue }
                    return Date(timeIntervalSince1970: until)
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw Failure.noAnswer
            }
            defer { group.cancelAll() }
            guard let until = try await group.next() else { throw Failure.noAnswer }
            return until
        }
    }
}
