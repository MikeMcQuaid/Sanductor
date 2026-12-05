import CryptoKit
import Darwin
import Foundation

/// A verified PAT for one agent process under the v1 sandbox account.
struct RepositoryTokenDelivery {
    // MARK: Internal

    let repositoryKey: String
    let sandboxUID: uid_t
    let value: String
    let expiresAt: Date

    static func checkFormat(_ value: String) throws {
        guard value.wholeMatch(of: /github_pat_[A-Za-z0-9_]+/) != nil else {
            throw SessionServiceError("Paste a fine-grained GitHub personal access token.")
        }
    }

    static func checkExpiry(_ expiresAt: Date) throws {
        let remaining = expiresAt.timeIntervalSinceNow
        guard remaining > 0, remaining <= Self.thirtyDays else {
            throw SessionServiceError("The GitHub token must expire within the next 30 days.")
        }
    }

    func withEnvironment(
        in workspace: String,
        for herdr: HerdrClient,
        launch: (String, @escaping @Sendable (String) async throws -> Void) async throws -> Void,
    ) async throws {
        try validate()
        let path = workspace + "/." + UUID().uuidString.prefix(Self.socketNameLength)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw SessionServiceError("The workspace path is too long for a GitHub token socket.")
        }

        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            unsafe buffer.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else {
            throw Self.failed
        }

        defer { Darwin.close(listener) }
        guard fcntl(listener, F_SETFD, FD_CLOEXEC) == 0, fcntl(listener, F_SETFL, O_NONBLOCK) == 0,
              withUnsafePointer(to: &address, { pointer in
                  unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { unixAddress in
                      unsafe Darwin.bind(listener, unixAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
                  }
              }) == 0
        else {
            throw Self.failed
        }

        defer { _ = unsafe Darwin.unlink(path) }
        guard listen(listener, 1) == 0 else {
            throw Self.failed
        }

        // Pin the response too: the workspace containing the socket is writable by the sandbox.
        let digest = SHA256.hash(data: Data(value.utf8)).map { unsafe String(format: "%02x", $0) }.joined()
        let receive = "set +x +a; unset GH_TOKEN GITHUB_TOKEN; "
            + "GH_TOKEN=\"$(/usr/bin/nc -d -U -w 15 " + path.shellQuoted + ")\" && "
            + "[ \"$(builtin printf '%s' \"${GH_TOKEN}\" | /usr/bin/shasum -a 256)\" = '" + digest + "  -' ] && "
            + "export GH_TOKEN GITHUB_TOKEN=\"${GH_TOKEN}\" || exit 1"
        try await launch(receive) { paneID in
            try await deliver(listener: listener, paneID: paneID, herdr: herdr)
        }
    }

    func validate() throws {
        try Self.checkFormat(value)
        try Self.checkExpiry(expiresAt)
    }

    // MARK: Private

    private static let thirtyDays: TimeInterval = 2_592_000
    private static let socketNameLength = 8
    private static let timeoutMilliseconds: Int32 = 12_000
    private static let failed: SessionServiceError = .init("Could not deliver the GitHub token to the agent pane.")

    private func deliver(listener: Int32, paneID: String, herdr: HerdrClient) async throws {
        let ready = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var descriptor = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                continuation.resume(returning: unsafe Darwin.poll(&descriptor, 1, Self.timeoutMilliseconds) == 1)
            }
        }
        try Task.checkCancellation()
        guard ready else {
            throw Self.failed
        }

        let peer = accept(listener, nil, nil)
        guard peer >= 0 else {
            throw Self.failed
        }

        let stream = FileHandle(fileDescriptor: peer, closeOnDealloc: true)
        var uid = uid_t()
        var gid = gid_t()
        var pid = pid_t()
        var size = socklen_t(MemoryLayout<pid_t>.size)
        var noSignal: Int32 = 1
        let flagSize = socklen_t(MemoryLayout.size(ofValue: noSignal))
        guard fcntl(peer, F_SETFD, FD_CLOEXEC) == 0,
              unsafe setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, flagSize) == 0,
              unsafe getpeereid(peer, &uid, &gid) == 0, uid == sandboxUID,
              unsafe getsockopt(peer, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
              try await herdr.pane(paneID, containsProcess: pid)
        else {
            throw Self.failed
        }

        try Task.checkCancellation()
        try validate()
        try stream.write(contentsOf: Data(value.utf8))
        try stream.close()
    }
}
