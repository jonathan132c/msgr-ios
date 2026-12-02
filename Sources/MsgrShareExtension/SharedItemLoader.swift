import Foundation
import UniformTypeIdentifiers

/// Reads what the share sheet handed over (MSGR-28.4-IOS) into `ShareItem`s: an image (any `public.image`), a web link
/// (`public.url` with an http or https scheme) or text (`public.plain-text`), checked in that order per provider. An
/// image is staged through the outbox INSIDE the provider's file callback, while its temporary file still exists, so
/// it is sealed straight from the sheet's file and never copied. Anything else is skipped. Nothing here logs.
public enum SharedItemLoader {
    /// The items of `providers`, in order. Stops — discarding every image it already staged — once `isCancelled`
    /// answers true (`.cancelled`) or a provider fails to load (`.failed`, `.tooLarge`); nothing usable is
    /// `.nothingToShare`.
    public static func load(
        _ providers: [NSItemProvider],
        outbox: ShareOutbox,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws(ShareOutboxError) -> [ShareItem] {
        var items: [ShareItem] = []
        for provider in providers {
            do {
                guard !isCancelled() else { throw ShareOutboxError.cancelled }
                if let item = try await item(from: provider, outbox: outbox, isCancelled: isCancelled) {
                    items.append(item)
                }
                guard !isCancelled() else { throw ShareOutboxError.cancelled }
            } catch {
                outbox.discard(items)
                throw (error as? ShareOutboxError) ?? .failed
            }
        }
        guard !items.isEmpty else { throw .nothingToShare }
        return items
    }

    private static func item(
        from provider: NSItemProvider,
        outbox: ShareOutbox,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> ShareItem? {
        if let imageType = provider.registeredTypeIdentifiers.first(where: { conforms($0, to: .image) }) {
            return try await image(from: provider, type: imageType, outbox: outbox, isCancelled: isCancelled)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let url = try await loadString(from: provider, type: UTType.url.identifier).flatMap(URL.init(string:))
            guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
                return nil
            }
            return .url(url)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            return try await loadString(from: provider, type: UTType.plainText.identifier).map(ShareItem.text)
        }
        return nil
    }

    private static func image(
        from provider: NSItemProvider,
        type: String,
        outbox: ShareOutbox,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> ShareItem {
        let contentType = UTType(type)?.preferredMIMEType ?? "image/jpeg"
        let staged: StagedImage = try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                guard let url else {
                    continuation.resume(throwing: ShareOutboxError.failed)
                    return
                }
                do {
                    try continuation.resume(
                        returning: outbox.stage(imageAt: url, contentType: contentType, isCancelled: isCancelled)
                    )
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return .image(staged)
    }

    /// The provider's item for `type` as a string: a `URL`'s absolute string, a string, or UTF-8 data.
    private static func loadString(from provider: NSItemProvider, type: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                if error != nil {
                    continuation.resume(throwing: ShareOutboxError.failed)
                    return
                }
                switch item {
                case let url as URL: continuation.resume(returning: url.absoluteString)
                case let string as String: continuation.resume(returning: string)
                case let data as Data: continuation.resume(returning: String(data: data, encoding: .utf8))
                default: continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func conforms(_ identifier: String, to type: UTType) -> Bool {
        UTType(identifier)?.conforms(to: type) ?? false
    }
}
