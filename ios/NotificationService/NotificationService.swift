import CryptoKit
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// Decrypts a Frigate notification that came through the Tender relay and adds its thumbnail.
final class NotificationService: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var task: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        self.content = content
        let info = request.content.userInfo
        guard let id = info["s"] as? String, let encoded = info["p"] as? String, let body = Data(base64Encoded: encoded),
              let sub = PushShared.load().first(where: { $0.id == id }),
              let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: sub.privateKey),
              let plain = try? WebPushDecryption.decrypt(body, privateKey: key, auth: sub.auth),
              let message = try? JSONDecoder().decode(PushShared.Message.self, from: plain)
        else {
            // The fallback text the relay sent.
            contentHandler(content)
            return
        }

        content.title = message.title ?? ""
        content.body = message.message ?? ""
        if PushShared.load().count > 1 { content.subtitle = sub.serverName }
        content.threadIdentifier = sub.serverID.uuidString
        var link = URLComponents()
        link.scheme = "frigate"
        if let review = message.id, !review.isEmpty, message.type != "test" {
            link.host = "event"
            link.path = "/" + review
        } else {
            link.host = "review"
        }
        link.queryItems = [URLQueryItem(name: "server", value: sub.serverName)]
        content.userInfo = ["url": link.url?.absoluteString ?? "frigate://review"]

        guard let image = message.image, !image.isEmpty else {
            contentHandler(content)
            return
        }
        task = Task { [weak self] in
            if let attachment = await Self.thumbnail(path: image, urls: sub.urls) {
                content.attachments = [attachment]
            }
            self?.finish()
        }
    }

    override func serviceExtensionTimeWillExpire() {
        task?.cancel()
        finish()
    }

    private func finish() {
        guard let handler = contentHandler, let content else { return }
        contentHandler = nil
        handler(content)
    }

    /// The thumbnail from the first address that answers, as JPEG: notifications show no WebP.
    private static func thumbnail(path: String, urls: [String]) async -> UNNotificationAttachment? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        let session = URLSession(configuration: config)
        for base in urls {
            guard !Task.isCancelled, var url = URL(string: base) else { continue }
            url.append(path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85) else { continue }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            guard (try? jpeg.write(to: file)) != nil else { return nil }
            return try? UNNotificationAttachment(identifier: "thumbnail", url: file,
                                                 options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier])
        }
        return nil
    }
}
