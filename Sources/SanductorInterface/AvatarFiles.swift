import Foundation

/// Serialises disk eviction with writes from concurrent owner downloads.
actor AvatarFiles {
    // MARK: Lifecycle

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Sanductor/Avatars")) {
        self.directory = directory
    }

    // MARK: Internal

    static let shared: AvatarFiles = .init()
    static let limit = 128
    static let byteLimit = 524_288

    func read(_ owner: String) -> Data? {
        let file = directory.appending(path: owner + ".png")
        guard let attributes = try? file.resourceValues(forKeys: Self.keys),
              attributes.isRegularFile == true, attributes.isSymbolicLink == false,
              let size = attributes.fileSize, size <= Self.byteLimit, let modified = attributes.contentModificationDate,
              modified > Date.now.addingTimeInterval(-Self.lifetime)
        else {
            return nil
        }

        return try? Data(contentsOf: file)
    }

    func save(_ data: Data, for owner: String) {
        guard data.count <= Self.byteLimit else {
            return
        }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appending(path: owner + ".png"), options: .atomic)
        prune()
    }

    func prune(now: Date = .now) {
        var folder = directory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(Self.keys),
        ) else {
            return
        }

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let images = files.compactMap { file -> (url: URL, date: Date)? in
            guard file.pathExtension == "png", let attributes = try? file.resourceValues(forKeys: Self.keys),
                  attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                  let date = attributes.contentModificationDate
            else {
                return nil
            }

            return (file, (attributes.fileSize ?? 0) > Self.byteLimit ? .distantPast : date)
        }
        .sorted { $0.date > $1.date }
        let oldest = now.addingTimeInterval(-Self.lifetime)
        for (index, file) in images.enumerated() where index >= Self.limit || file.date <= oldest {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    // MARK: Private

    private static let keys: Set<URLResourceKey> = [
        .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ]
    private static let lifetime: TimeInterval = 2_592_000

    private let directory: URL
}
