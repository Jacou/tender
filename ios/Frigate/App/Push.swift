import CryptoKit
import SwiftUI
import UIKit
import UserNotifications

/// Native push notifications through the Tender relay (still hidden: Settings, tap the version
/// seven times).
///
/// For each server the app makes a key pair, registers a subscription at the relay and gives
/// Frigate the relay's address as a Web Push subscription. Frigate encrypts its notifications
/// for the key, the relay passes them to Apple, and the notification service extension
/// decrypts them. Which cameras notify, the cooldown and pausing stay Frigate's own settings.
@MainActor @Observable
final class PushManager {
    static let shared = PushManager()

    private(set) var subscriptions: [PushShared.Subscription] = PushShared.load()
    private(set) var deviceToken: String?
    private(set) var registrationError: String?
    /// Servers waiting for the relay or Frigate.
    private(set) var busy: Set<UUID> = []
    private(set) var errors: [UUID: String] = [:]
    /// Frigate reads its push subscriptions when it starts: a new one works after a restart.
    private(set) var needsRestart: Set<UUID> = []
    /// A notification's link, opened once the servers are connected.
    var pendingURL: URL?

    private var tokenWaiters: [CheckedContinuation<String?, Never>] = []

    static let relayKey = "pushRelay"
    var relay: String { UserDefaults.standard.string(forKey: Self.relayKey)?.trimmingCharacters(in: .whitespaces) ?? "" }

    /// Debug builds get their token from Apple's sandbox, TestFlight and the App Store from production.
    static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    func subscription(for serverID: UUID) -> PushShared.Subscription? {
        subscriptions.first { $0.serverID == serverID }
    }

    // MARK: Device token

    func didRegister(token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        NSLog("Tender push token: \(hex)")
        #endif
        deviceToken = hex
        registrationError = nil
        tokenWaiters.forEach { $0.resume(returning: hex) }
        tokenWaiters = []
        Task { await updateTokens() }
    }

    func didFailToRegister(_ error: Error) {
        registrationError = error.localizedDescription
        tokenWaiters.forEach { $0.resume(returning: nil) }
        tokenWaiters = []
    }

    /// Asks for permission and the device token.
    private func token() async throws -> String {
        let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else { throw PushError.denied }
        if let deviceToken { return deviceToken }
        UIApplication.shared.registerForRemoteNotifications()
        let token = await withCheckedContinuation { continuation in
            tokenWaiters.append(continuation)
            Task {
                try? await Task.sleep(for: .seconds(20))
                if !tokenWaiters.isEmpty {
                    tokenWaiters.forEach { $0.resume(returning: nil) }
                    tokenWaiters = []
                }
            }
        }
        guard let token else { throw PushError.noToken(registrationError) }
        return token
    }

    /// At launch: a fresh device token for the relay, if notifications are on anywhere.
    func start() {
        guard !subscriptions.isEmpty else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// On the push screen: the device token, if notifications are already allowed.
    func refreshToken() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized { UIApplication.shared.registerForRemoteNotifications() }
    }

    // MARK: Turning it on and off

    func enable(_ conn: ServerConnection) async {
        let serverID = conn.server.id
        busy.insert(serverID)
        errors[serverID] = nil
        defer { busy.remove(serverID) }
        do {
            guard let client = conn.client else { throw PushError.offline }
            guard let relayURL = URL(string: relay), relayURL.scheme == "https" else { throw PushError.noRelay }
            // Without an email address Frigate sends no notifications at all.
            let config = try JSONSerialization.jsonObject(with: try await client.data("api/config")) as? [String: Any]
            let email = (config?["notifications"] as? [String: Any])?["email"] as? String
            guard let email, !email.isEmpty else { throw PushError.noEmail }
            let token = try await token()

            // Frigate answers 400 when its notifications are off.
            let vapid: String
            do {
                vapid = try JSONDecoder().decode(String.self, from: try await client.data("api/notifications/pubkey"))
            } catch FrigateError.http(400, _) { throw PushError.frigateOff }

            struct Created: Decodable { var id: String; var secret: String; var endpoint: String }
            guard let created: Created = try await relayRequest(relayURL, "v1/subscriptions", method: "POST", json: [
                "platform": "apns", "environment": Self.environment, "token": token, "vapid": vapid,
            ]) else { throw PushError.relay(201, nil) }

            let key = P256.KeyAgreement.PrivateKey()
            var auth = Data(count: 16)
            _ = auth.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
            let sub = PushShared.Subscription(
                id: created.id, secret: created.secret, relay: relayURL.absoluteString, endpoint: created.endpoint,
                serverID: serverID, serverName: conn.server.name, urls: Self.urls(conn.server),
                privateKey: key.rawRepresentation, auth: auth, token: token, environment: Self.environment,
                cameraNames: Dictionary(conn.cameras.map { ($0.name, $0.displayName) }) { a, _ in a },
                authToken: Self.authToken(conn.server))
            do {
                try await client.post("api/notifications/register", json: ["sub": [
                    "endpoint": created.endpoint,
                    "keys": ["p256dh": key.publicKey.x963Representation.base64URL, "auth": auth.base64URL],
                ]])
            } catch {
                await delete(sub)
                throw error
            }
            // One subscription per server: an older one stops at the relay, and Frigate drops it.
            if let old = subscription(for: serverID) { await delete(old) }
            subscriptions.removeAll { $0.serverID == serverID }
            subscriptions.append(sub)
            PushShared.save(subscriptions)
            needsRestart.insert(serverID)
        } catch {
            errors[serverID] = error.localizedDescription
        }
    }

    func restartFrigate(_ conn: ServerConnection) async {
        let serverID = conn.server.id
        guard let client = conn.client else { return }
        busy.insert(serverID)
        defer { busy.remove(serverID) }
        do {
            try await client.restart()
            // Done once its API answers again; with many cameras that can take minutes.
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(3))
                if (try? await client.version(timeout: 3)) != nil {
                    needsRestart.remove(serverID)
                    break
                }
            }
            await conn.refresh(reloadConfig: true)
        } catch {
            errors[serverID] = error.localizedDescription
        }
    }

    /// The relay forgets the subscription, so Frigate's next notification gets "gone" and
    /// Frigate removes it too.
    func disable(_ serverID: UUID) async {
        guard let sub = subscription(for: serverID) else { return }
        busy.insert(serverID)
        defer { busy.remove(serverID) }
        await delete(sub)
        subscriptions.removeAll { $0.id == sub.id }
        PushShared.save(subscriptions)
        errors[serverID] = nil
    }

    private func delete(_ sub: PushShared.Subscription) async {
        guard let url = URL(string: sub.relay) else { return }
        let _: Empty? = try? await relayRequest(url, "v1/subscriptions/\(sub.id)", method: "DELETE", secret: sub.secret)
    }

    /// Keeps what the extension needs current (names, addresses, camera names, the sign-in
    /// cookie), and drops servers that were removed.
    func sync(_ model: AppModel) async {
        let servers = model.servers
        var changed = false
        for (i, sub) in subscriptions.enumerated() {
            guard let server = servers.first(where: { $0.id == sub.serverID }) else { continue }
            var updated = sub
            updated.serverName = server.name
            updated.urls = Self.urls(server)
            if let conn = model.connections[server.id] {
                let cameras = conn.cameras
                if !cameras.isEmpty { updated.cameraNames = Dictionary(cameras.map { ($0.name, $0.displayName) }) { a, _ in a } }
                if let token = Self.authToken(server) { updated.authToken = token }
            }
            if updated != sub {
                subscriptions[i] = updated
                changed = true
            }
        }
        for sub in subscriptions where !servers.contains(where: { $0.id == sub.serverID }) {
            await delete(sub)
            subscriptions.removeAll { $0.id == sub.id }
            changed = true
        }
        if changed { PushShared.save(subscriptions) }
    }

    /// Frigate's sign-in cookie for the server, when it has auth on.
    private static func authToken(_ server: ServerConfig) -> String? {
        urls(server).compactMap(URL.init(string:))
            .flatMap { HTTPCookieStorage.shared.cookies(for: $0) ?? [] }
            .first { $0.name == "frigate_token" }?.value
    }

    private func updateTokens() async {
        guard let deviceToken else { return }
        for (i, sub) in subscriptions.enumerated() where sub.token != deviceToken {
            guard let url = URL(string: sub.relay) else { continue }
            do {
                let _: Empty? = try await relayRequest(url, "v1/subscriptions/\(sub.id)", method: "PUT", secret: sub.secret,
                                                       json: ["token": deviceToken, "environment": Self.environment])
                subscriptions[i].token = deviceToken
            } catch {
                errors[sub.serverID] = error.localizedDescription
            }
        }
        PushShared.save(subscriptions)
    }

    private static func urls(_ server: ServerConfig) -> [String] {
        [server.url, server.remoteURL].compactMap { $0 }.filter { !$0.isEmpty }
    }

    // MARK: Relay requests

    private struct Empty: Decodable {}

    private func relayRequest<T: Decodable>(_ base: URL, _ path: String, method: String, secret: String? = nil,
                                            json: [String: Any]? = nil) async throws -> T? {
        var req = URLRequest(url: base.appending(path: path))
        req.httpMethod = method
        req.timeoutInterval = 15
        if let secret { req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw PushError.relay(status, detail)
        }
        if data.isEmpty { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum PushError: LocalizedError {
    case denied, noToken(String?), offline, noRelay, frigateOff, noEmail, relay(Int, String?)

    var errorDescription: String? {
        switch self {
        case .denied: return L("Notifications are turned off for Tender in the system settings.")
        case .noToken(let detail): return L("Apple did not give this device a push address.") + (detail.map { " \($0)" } ?? "")
        case .offline: return L("The server is offline.")
        case .noRelay: return L("Enter the relay's https address first.")
        case .frigateOff: return L("Turn on notifications in Frigate's settings first.")
        case .noEmail: return L("Frigate sends notifications only with an email address in its notification settings.")
        case .relay(let code, let detail): return L("The relay returned \(code)\(detail.map { ": \($0)" } ?? "").")
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: App delegate

extension AppDelegate: UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        PushManager.shared.start()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.didRegister(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushManager.shared.didFailToRegister(error)
    }

    /// Shown while the app is open too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Tapping one opens its review item.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let link = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: link) else { return }
        await MainActor.run { PushManager.shared.pendingURL = url }
    }
}

// MARK: Settings

/// The hidden test screen: the relay's address and a switch per server.
struct PushSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PushManager.relayKey) private var relay = ""
    @AppStorage("pushLab") private var pushLab = false
    @State private var confirmRestart: UUID?
    private var push: PushManager { .shared }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ScreenTitle(text: L("Push notifications"), showsBack: true).padding(.top, 8)
                Text("Test version, only visible to you. Frigate sends its notifications through the relay to Apple, encrypted for this device.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)

                SectionLabel(text: L("Relay")).padding(.top, 10)
                TextField("https://…", text: $relay)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .padding(12).card()

                SectionLabel(text: L("Servers")).padding(.top, 10)
                ForEach(model.orderedConnections) { conn in
                    serverRow(conn)
                }

                Group {
                    if let token = push.deviceToken {
                        Text("Push address: \(String(token.prefix(12)))… (\(PushManager.environment))")
                    } else if let error = push.registrationError {
                        Text(error)
                    }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                .padding(.top, 6)

                Button(L("Hide push notifications")) {
                    pushLab = false
                    dismiss()
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.top, 20)
            }
            .padding(.horizontal, 16).readableWidth()
            .padding(.bottom, 24)
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task { await push.refreshToken() }
        .alert(L("Restart Frigate?"), isPresented: Binding(get: { confirmRestart != nil }, set: { if !$0 { confirmRestart = nil } })) {
            Button(L("Restart"), role: .destructive) {
                if let id = confirmRestart, let conn = model.connections[id] { Task { await push.restartFrigate(conn) } }
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text("Live view, recording and detection stop for about half a minute.")
        }
    }

    private func serverRow(_ conn: ServerConnection) -> some View {
        let id = conn.server.id
        let on = push.subscription(for: id) != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(conn.server.name).font(.system(size: 16, weight: .semibold))
                Spacer()
                if push.busy.contains(id) {
                    ProgressView().controlSize(.small)
                }
                Toggle("", isOn: Binding(get: { on }, set: { value in
                    Task { value ? await push.enable(conn) : await push.disable(id) }
                }))
                .labelsHidden()
                .disabled(push.busy.contains(id) || (!on && conn.client == nil))
            }
            if let error = push.errors[id] {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.warning)
            }
            if on && push.needsRestart.contains(id) {
                Text("Frigate sends notifications to this device after a restart.")
                    .font(.system(size: 13)).foregroundStyle(Theme.textSecondary)
                Button(L("Restart Frigate")) { confirmRestart = conn.server.id }
                    .font(.system(size: 14, weight: .semibold))
                    .disabled(push.busy.contains(id))
            } else if on {
                Button(L("Send test notification")) { _ = conn.command("notification_test", "notification_test") }
                    .font(.system(size: 14, weight: .semibold))
            }
        }
        .padding(14).card()
    }
}
