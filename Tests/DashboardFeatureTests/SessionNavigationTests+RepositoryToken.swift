import AppKit
@testable import DashboardFeature
@testable import SanductorData
import SwiftUI
import Synchronization
import Testing

extension SessionNavigationTests {
    @Test(arguments: [false, true])
    func `resume last session uses the form's current repository access`(hasToken: Bool) async throws {
        let fixture = Fixture(runner: TokenFormRunner())
        defer { fixture.close() }
        var service = fixture.model.service
        service.readRepositoryToken = { _ in
            hasToken ? KeychainPassword(value: "github_pat_fixture", expiresAt: nil) : nil
        }
        service.storeRepositoryToken = { key, _, _ in #expect(key == "U_test/R_test") }
        let model = DashboardModel(service: service, store: fixture.model.store, github: fixture.model.github)
        let item = try #require(fixture.model.groups.first?.items.first)
        var resumed = [String?]()
        let host = NSHostingView(rootView: CreateSessionPane(
            worktree: item.worktree,
            model: model,
            canResume: true,
            onResume: { resumed.append($0) },
            onStarted: { Issue.record("Resume must continue the existing conversation") },
        ))
        let window = Fixture.window(hosting: host)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func checkingAccess(in view: NSView) -> Bool {
            view is NSProgressIndicator || view.subviews.contains { checkingAccess(in: $0) }
        }
        func toggleAndResume(expecting expected: [String?]) async throws {
            try clickRepositoryAccess(in: host, window: window)
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            } while checkingAccess(in: host) && ContinuousClock.now < deadline
            try #require(checkingAccess(in: host) == false)
            try clickRepositoryAccess(in: host, window: window, help: "Continue this worktree")
            repeat {
                try await Task.sleep(for: .milliseconds(10))
            } while resumed.count < expected.count && ContinuousClock.now < deadline
            #expect(resumed == expected)
        }
        try await toggleAndResume(expecting: hasToken ? ["U_test/R_test"] : [])
        try await toggleAndResume(expecting: hasToken ? ["U_test/R_test", nil] : [nil])
    }

    @Test(arguments: [false, true])
    func `requesting repository access holds the draft until cleared`(inWorktree: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let draft = "Read this repository’s issues"
        let restore = Fixture.overriding([
            AgentSessionForm.promptKey: draft, "agentKind": "claude", "agentModel": "sonnet", "agentEffort": "high",
        ])
        defer { restore() }
        @Bindable var state = TokenFormState()
        var submitted: String?
        let host = NSHostingView(rootView: AgentSessionForm(
            tokenRequest: $state.request,
            model: fixture.model,
            repository: fixture.repository,
            worktreePath: inWorktree ? fixture.repository.path : nil,
            submitTitle: "Start agent",
            submitHelp: "Start",
        ) { submission in submitted = submission.prompt })
        let window = Fixture.window(hosting: host)
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        try clickRepositoryAccess(in: host, window: window)
        try await Task.sleep(for: .milliseconds(100))
        try fixture.submit(in: host, windowNumber: window.windowNumber, expectHandled: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(submitted == nil)
        #expect(UserDefaults.standard.string(forKey: AgentSessionForm.promptKey) == draft)
        try clickRepositoryAccess(in: host, window: window)
        try await Task.sleep(for: .milliseconds(100))
        try fixture.submit(in: host, windowNumber: window.windowNumber)
        try await Task.sleep(for: .milliseconds(100))
        #expect(submitted == draft)
    }

    @Test(arguments: [false, true])
    func `only the GitHub button opens the host PAT form`(restored: Bool) async throws {
        let fixture = Fixture(runner: TokenFormRunner())
        defer { fixture.close() }
        @Bindable var state = TokenFormState()
        state.request.isRequested = restored
        var opened = [URL]()
        let host = NSHostingView(rootView: VStack(alignment: .leading) {
            RepositoryTokenCheck(
                service: fixture.model.service,
                path: fixture.repository.path,
                request: $state.request,
            ) { opened.append($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding())
        let window = Fixture.window(hosting: host)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(opened.isEmpty)
        if restored {
            try clickRepositoryAccess(in: host, window: window)
            try await Task.sleep(for: .milliseconds(100))
            try #require(state.request.isRequested == false)
        }
        try clickRepositoryAccess(in: host, window: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(opened.isEmpty)
        try clickRepositoryAccess(in: host, window: window, help: "token form on GitHub")
        #expect(state.request.isRequested)
        #expect(state.request.blocksLaunch(at: fixture.repository.path))
        #expect(opened.count == 1)
        let url = try #require(opened.first)
        let form = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(form.host == "github.com")
        #expect(form.queryItems?.contains(URLQueryItem(name: "name", value: "Sanductor org/repo")) == true)
    }

    @Test
    func `saving a pasted PAT enables launch and reuses the saved token`() async throws {
        let fixture = Fixture(runner: TokenFormRunner())
        defer { fixture.close() }
        var service = fixture.model.service
        let keychain = Mutex([String: KeychainPassword]())
        service.readRepositoryToken = { key in keychain.withLock { $0[key] } }
        service.storeRepositoryToken = { key, token, _ in keychain.withLock { $0[key] = token } }
        @Bindable var state = TokenFormState()
        let path = fixture.repository.path
        var opens = 0
        let host = NSHostingView(rootView: VStack(alignment: .leading) {
            RepositoryTokenCheck(service: service, path: path, request: $state.request) { _ in opens += 1 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding())
        let window = Fixture.window(hosting: host)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        try clickRepositoryAccess(in: host, window: window)
        func secureField(in view: NSView) -> NSSecureTextField? {
            view as? NSSecureTextField ?? view.subviews.lazy.compactMap { secureField(in: $0) }.first
        }
        for _ in 0 ..< 100 where secureField(in: host) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        host.layoutSubtreeIfNeeded()
        let field = try #require(secureField(in: host))
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("github_pat_fixture", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        try clickRepositoryAccess(in: host, window: window, help: "save it in your Keychain")
        for _ in 0 ..< 100 where state.request.approved == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(state.request.blocksLaunch(at: path) == false)
        #expect(keychain.withLock { $0["U_test/R_test"]?.value } == "github_pat_fixture")
        try clickRepositoryAccess(in: host, window: window)
        try await Task.sleep(for: .milliseconds(100))
        try clickRepositoryAccess(in: host, window: window)
        for _ in 0 ..< 100 where state.request.approved == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.request.approved?.id == "U_test/R_test")
        #expect(opens == 0)
    }

    private struct TokenFormRunner: ProcessRunner {
        nonisolated static let hour: TimeInterval = 3_600
        nonisolated static let address =
            "https://github.com/settings/personal-access-tokens/new?target_name=org&expires_in=30&issues=read"

        @concurrent
        func run(
            _ arguments: [String],
            workingDirectory _: String?,
            environment _: [String: String],
            outputLimit _: Int?,
        ) async -> ProcessResult {
            let output =
                switch arguments.first {
                case "git":
                    "https://github.com/org/repo"

                case "gh":
                    switch arguments.last {
                    case "user":
                        "HTTP/2.0 200 OK\r\nGitHub-Authentication-Token-Expiration: "
                            + Date.now.addingTimeInterval(Self.hour).ISO8601Format() + "\r\n\r\nU_test"

                    case "repos/org/repo":
                        "R_test"

                    default:
                        #"{"id":"R_test","nameWithOwner":"org/repo","accountID":"U_test"}"#
                    }

                case "/usr/bin/id":
                    String(getuid())

                case "sv-gh-token":
                    Self.address

                default:
                    ""
                }
            return ProcessResult(status: 0, standardOutput: output, standardError: "")
        }
    }

    private func clickRepositoryAccess(in host: NSView, window: NSWindow, help: String = "30-day token") throws {
        func checkbox(in view: NSView) -> NSView? {
            if view.toolTip?.contains(help) == true {
                view
            } else {
                view.subviews.lazy.compactMap { checkbox(in: $0) }.first
            }
        }
        host.layoutSubtreeIfNeeded()
        let toggle = try #require(checkbox(in: host))
        let centre = toggle.bounds.midY
        let location = toggle.convert(NSPoint(x: toggle.bounds.minX + centre, y: centre), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            try window.sendEvent(#require(NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1,
            )))
        }
    }
}

// MARK: - TokenFormState

@Observable
private final class TokenFormState {
    // MARK: Lifecycle

    deinit {
        // No resources to release.
    }

    // MARK: Internal

    var request: RepositoryTokenRequest = .init()
}
