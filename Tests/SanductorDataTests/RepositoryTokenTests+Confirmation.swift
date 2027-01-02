import Foundation
@testable import SanductorData
import Synchronization
import Testing

extension RepositoryTokenTests {
    @Test
    func `resume fallbacks deliver the approved token to the replacement agent`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await TestSupport.runGit(["remote", "add", "origin", "https://github.com/org/repo"], in: path)
        let helper = RecordingRunner()
        helper.standardOutput = String(getuid())
        var service = world.service(
            herdr: world.herdr, github: GitHubClient(runner: TokenAPIRunner()) { true }, processes: helper,
        )
        service.readRepositoryToken = { _ in KeychainPassword(value: TokenAPIRunner.token, expiresAt: nil) }
        service.storeRepositoryToken = { key, _, _ in #expect(key == "U_one/R_one") }
        let verify = #"/bin/sh -c '[ -n "$GH_TOKEN" ] && [ "$GH_TOKEN" = "$GITHUB_TOKEN" ] && touch resumed'"#
        try await service.start(
            sessionName: "resume-test",
            directory: path,
            trying: [("false", nil), (verify + "; command cat >/dev/null", nil)],
            repositoryTokenID: "U_one/R_one",
        )
        #expect(FileManager.default.fileExists(atPath: path + "/resumed"))
    }

    @Test
    func `a token and its expiry are saved for its account and repository and rechecked at launch`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await TestSupport.runGit(["remote", "add", "origin", "https://github.com/org/repo"], in: path)
        let github = TokenAPIRunner()
        let helper = RecordingRunner()
        helper.standardOutput = "https://github.com/settings/personal-access-tokens/new?target_name=org&expires_in=30"
        var service = world.service(
            herdr: world.herdr, github: GitHubClient(runner: github) { true }, processes: helper,
        )
        let keychain = Mutex([String: KeychainPassword]())
        service.readRepositoryToken = { key in keychain.withLock { $0[key] } }
        service.storeRepositoryToken = { key, token, _ in keychain.withLock { $0[key] = token } }
        guard case let .create(key, name, _, _) = try await service.repositoryTokenEligibility(at: path) else {
            Issue.record("The missing token must offer the GitHub form")
            return
        }

        #expect(name == "org/repo" && key == "U_one/R_one")
        helper.standardOutput = String(getuid())
        _ = try await service.saveRepositoryToken(TokenAPIRunner.token, for: key, at: path)
        #expect(keychain.withLock { $0[key]?.value } == TokenAPIRunner.token)
        guard case let .ready(approved, _, expiry) = try await service.repositoryTokenEligibility(at: path) else {
            Issue.record("The saved PAT should enable a new launch")
            return
        }

        #expect(keychain.withLock { $0[key]?.expiresAt } == expiry)
        #expect(keychain.withLock { $0[key]?.repository } == name)
        let options = AgentLaunchOptions(repositoryTokenID: approved)
        let delivery = try #require(await service.repositoryToken(for: options, at: path))
        #expect(delivery.value == TokenAPIRunner.token && delivery.sandboxUID == getuid())
        await github.setRepo("R_other")
        await #expect(throws: SessionServiceError.self) {
            try await service.checkTokenTarget(delivery.repositoryKey, at: path)
        }
        await #expect(throws: SessionServiceError.self) { try await service.repositoryToken(for: options, at: path) }
        await #expect(throws: SessionServiceError.self) {
            _ = try await service.saveRepositoryToken(TokenAPIRunner.token, for: key, at: path)
        }
        await github.setRepo("R_one")
        await github.setAccount("U_other")
        await #expect(throws: SessionServiceError.self) { try await service.repositoryToken(for: options, at: path) }
        await github.setAccount("U_one")
        await github.setIssue(.revoked)
        await #expect(throws: SessionServiceError.self) { try await service.repositoryToken(for: options, at: path) }
        helper.standardOutput = "https://github.com/settings/personal-access-tokens/new?target_name=org&expires_in=30"
        guard case let .create(_, _, _, notice) = try await service.repositoryTokenEligibility(at: path) else {
            Issue.record("A revoked PAT must offer a replacement")
            return
        }

        #expect(notice?.contains("authenticate") == true)
    }

    @Test(arguments: [false, true])
    func `expired tokens are discarded and legacy tokens acquire their verified expiry`(expired: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await TestSupport.runGit(["remote", "add", "origin", "https://github.com/org/repo"], in: path)
        let api = TokenAPIRunner()
        let helper = RecordingRunner()
        helper.standardOutput = "https://github.com/settings/personal-access-tokens/new?target_name=org&expires_in=30"
        var service = world.service(herdr: world.herdr, github: GitHubClient(runner: api) { true }, processes: helper)
        let key = "U_one/R_one"
        let saved = Mutex<KeychainPassword?>(KeychainPassword(
            value: expired ? "expired-fixture" : TokenAPIRunner.token, expiresAt: expired ? .distantPast : nil,
        ))
        service.readRepositoryToken = { _ in saved.withLock { $0 } }
        service.storeRepositoryToken = { id, token, mode in
            #expect(id == key && mode == .refresh)
            saved.withLock { $0 = token }
        }
        service.removeExpiredRepositoryTokens = { id, now in
            #expect(id == key)
            saved.withLock { token in
                #expect((token?.expiresAt ?? .distantFuture) <= now)
                token = nil
            }
        }
        switch try await service.repositoryTokenEligibility(at: path) {
        case let .create(id, _, _, _):
            #expect(expired && id == key)
            #expect(saved.withLock { $0 == nil })

        case let .ready(id, _, expiry):
            #expect(expired == false && id == key && expiry > .now)
            #expect(saved.withLock { $0?.expiresAt } == expiry)

        case .blocked:
            Issue.record("Expected a saved token or a replacement form")
        }
    }

    @Test
    func `settings resolves old token names and verifies replacements without a checkout`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let api = TokenAPIRunner()
        let helper = RecordingRunner()
        helper.standardOutput = "https://github.com/settings/personal-access-tokens/new?target_name=org&expires_in=30"
        var service = world.service(herdr: world.herdr, github: GitHubClient(runner: api) { true }, processes: helper)
        let old = SavedRepositoryToken(id: "U_one/R_one", expiresAt: nil, repository: nil)
        let saved = Mutex<KeychainPassword?>(nil)
        service.readRepositoryToken = { _ in
            Issue.record("Settings must not read the existing password")
            return nil
        }
        service.storeRepositoryToken = { key, new, mode in
            #expect(key == old.id && mode == .replace)
            saved.withLock { $0 = new }
        }
        let rows = await service.resolvingTokenNames([old])
        #expect(rows.first?.displayName == "org/repo")
        _ = try await service.replacementForm(for: old)
        #expect(helper.commands.last == ["sv-gh-token", "--days", "30", "url", "org/repo"])
        await api.setAccount("U_other")
        await #expect(throws: SessionServiceError.self) {
            try await service.replaceRepositoryToken(old, with: TokenAPIRunner.token)
        }
        await api.setAccount("U_one")
        await api.setIssue(.revoked)
        await #expect(throws: SessionServiceError.self) {
            try await service.replaceRepositoryToken(old, with: TokenAPIRunner.token)
        }
        #expect(saved.withLock { $0 == nil })
        await api.setIssue(nil)
        try await service.replaceRepositoryToken(old, with: TokenAPIRunner.token)
        let replacement = try #require(saved.withLock { $0 })
        #expect(replacement.repository == "org/repo" && replacement.value == TokenAPIRunner.token)
        #expect(replacement.expiresAt != nil)
    }

    @Test(arguments: TokenIssue.allCases)
    func `unusable tokens never reach Keychain`(issue: TokenIssue) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        try await TestSupport.runGit(
            ["remote", "add", "origin", "https://github.com/org/repo"], in: world.repository.path,
        )
        let api = TokenAPIRunner()
        await api.setIssue(issue)
        let helper = RecordingRunner()
        helper.standardOutput = String(getuid())
        var service = world.service(herdr: world.herdr, github: GitHubClient(runner: api) { true }, processes: helper)
        service.storeRepositoryToken = { _, _, _ in Issue.record("Saved an unusable PAT") }
        let value = issue == .classic ? "ghp_fixture" : TokenAPIRunner.token
        await #expect(throws: SessionServiceError.self) {
            _ = try await service.saveRepositoryToken(value, for: "U_one/R_one", at: world.repository.path)
        }
    }

    enum TokenIssue: CaseIterable {
        case classic
        case expired
        case longLived
        case missingExpiry
        case revoked
        case wrongAccount
        case wrongRepo
        case denied
    }

    private actor TokenAPIRunner: ProcessRunner {
        // MARK: Internal

        static let token = "github_pat_fixture"

        var account = "U_one"
        var repo = "R_one"
        var issue: TokenIssue?

        func setRepo(_ value: String) {
            repo = value
        }

        func setAccount(_ value: String) {
            account = value
        }

        func setIssue(_ value: TokenIssue?) {
            issue = value
        }

        func run(
            _ arguments: [String], workingDirectory: String?, environment: [String: String], outputLimit _: Int?,
        ) -> ProcessResult {
            #expect(workingDirectory == nil)
            #expect(arguments.joined().contains(Self.token) == false)
            let output: String
            var status: Int32 = 0
            if arguments.contains("graphql") {
                #expect(environment["GH_TOKEN"] == nil)
                let target = #"{"accountID":"\#(account)","id":"\#(repo)","nameWithOwner":"org/repo"}"#
                output = arguments.contains("ids[]=R_one") ? "[" + target + "]" : target
            } else {
                #expect(environment["GH_TOKEN"] == Self.token)
                if arguments.last == "user" {
                    let expiry: String =
                        switch issue {
                        case .expired:
                            "2000-01-01 00:00:00 UTC"

                        case .longLived:
                            "2400-01-01 00:00:00 UTC"

                        default:
                            Date.now
                                .addingTimeInterval(Self.hour)
                                .ISO8601Format()
                                .replacing("T", with: " ")
                                .replacing("Z", with: " UTC")
                        }
                    let header = issue == .missingExpiry ? ""
                        : "GitHub-Authentication-Token-Expiration: " + expiry + "\r\n"
                    output = "HTTP/2.0 200 OK\r\n" + header + "\r\n" + (issue == .wrongAccount ? "U_other" : account)
                    status = issue == .revoked ? 1 : 0
                } else {
                    #expect(arguments.last == "repos/org/repo")
                    output = issue == .wrongRepo ? "R_other" : repo
                    status = issue == .denied ? 1 : 0
                }
            }
            return ProcessResult(status: status, standardOutput: output, standardError: "")
        }

        // MARK: Private

        private static let hour: TimeInterval = 3_600
    }
}
