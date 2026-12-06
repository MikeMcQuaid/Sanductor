import Foundation
import ImageIO
import SwiftUI

// MARK: - OwnerAvatarStore

/// One cached image per owner, shared by every repository on both platforms.
@Observable
final class OwnerAvatarStore {
    // MARK: Lifecycle

    init() { /* The app shares one store; tests own isolated caches. */ }

    deinit { /* The shared store lives for the process. */ }

    // MARK: Internal

    static let shared: OwnerAvatarStore = .init()

    private(set) var images: [String: CGImage] = [:]

    @discardableResult
    func load(
        _ owner: String,
        download: @escaping (URL, String) async throws -> Data? = OwnerAvatarStore.download,
    ) -> Task<Void, Never>? {
        guard images[owner] == nil, missing.contains(owner) == false,
              owner.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil,
              let url = URL(string: "https://github.com/" + owner + ".png?size=64"),
              inFlight.insert(owner).inserted
        else {
            return nil
        }

        // A row scrolling away must not cancel another row's shared download.
        return Task {
            defer { inFlight.remove(owner) }
            let data: Data?
            do {
                data = try await download(url, owner)
            } catch {
                return
            }
            loaded.append(owner)
            if loaded.count > AvatarFiles.limit {
                let oldest = loaded.removeFirst()
                missing.remove(oldest)
                images.removeValue(forKey: oldest)
            }
            guard let data, data.count <= AvatarFiles.byteLimit,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                // A missing avatar must not retry on every row render.
                missing.insert(owner)
                return
            }

            images[owner] = image
        }
    }

    // MARK: Private

    private nonisolated static let httpOK = 200
    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    private var inFlight: Set<String> = []
    private var missing: Set<String> = []
    private var loaded: [String] = []

    /// Disk reads and downloads stay outside view evaluation and the main actor.
    @concurrent
    private nonisolated static func download(from url: URL, owner: String) async throws -> Data? {
        if let data = await AvatarFiles.shared.read(owner) {
            return data
        }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == httpOK else {
            return nil
        }

        await AvatarFiles.shared.save(data, for: owner)
        return data
    }
}

// MARK: - OwnerAvatar

/// A public GitHub avatar with a placeholder and a per-owner disk cache.
public struct OwnerAvatar: View {
    // MARK: Lifecycle

    /// Creates an avatar for a GitHub login, nil when unknown.
    public init(owner: String?, size: CGFloat, placeholder: String = "folder.fill") {
        self.owner = owner?.lowercased()
        self.size = size
        self.placeholder = placeholder
    }

    // MARK: Public

    /// A native menu image using the same cache as sidebar rows.
    public var menuImage: Image {
        if let image = owner.flatMap({ store.images[$0] }) {
            Image(decorative: image, scale: CGFloat(image.width) / size).renderingMode(.original)
        } else {
            // swiftlint:disable:next accessibility_label_for_image - Native menu labels supply the accessible title.
            Image(systemName: placeholder)
        }
    }

    public var body: some View {
        Group {
            if let image = owner.flatMap({ store.images[$0] }) {
                Image(decorative: image, scale: 1).resizable()
            } else {
                Image(systemName: placeholder).interfaceFont(.caption)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: owner) {
            if let owner {
                store.load(owner)
            }
        }
    }

    /// Also sweep caches left by earlier versions when the dashboard has no avatars.
    public static func cleanCache() async {
        await AvatarFiles.shared.prune()
    }

    /// Native menus need their images loaded before opening.
    public static func preload(_ owners: [String]) {
        for login in Set(owners.map { $0.lowercased() }) {
            OwnerAvatarStore.shared.load(login)
        }
    }

    // MARK: Private

    private var store: OwnerAvatarStore = .shared
    private let owner: String?
    private let size: CGFloat
    private let placeholder: String
}
