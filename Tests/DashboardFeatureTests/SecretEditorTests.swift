import AppKit
@testable import DashboardFeature
@testable import SanductorData
import SwiftUI
import Testing

@MainActor
struct SecretEditorTests {
    // MARK: Internal

    @Test(arguments: [nil, "Existing service"])
    func `adding and rotating use an empty native password field`(existing: String?) async throws {
        let host = NSHostingView(rootView: SecretEditorSheet(item: .prompt(existing)))
        let window = SessionNavigationTests.Fixture.window(hosting: host)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let field = try #require(passwordField(in: host))
        #expect(field.stringValue.isEmpty)
    }

    @Test
    func `replacing a repository token opens an empty password field`() async throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let token = SavedRepositoryToken(id: "account/repo", expiresAt: nil, repository: "owner/project")
        let host = NSHostingView(rootView: SecretEditorSheet(item: .token(token, fixture.model.service)))
        let window = SessionNavigationTests.Fixture.window(hosting: host)
        defer { window.close() }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        #expect(try #require(passwordField(in: host)).stringValue.isEmpty)
    }

    // MARK: Private

    private func passwordField(in view: NSView) -> NSSecureTextField? {
        if let field = view as? NSSecureTextField {
            return field
        }
        return view.subviews.lazy.compactMap { passwordField(in: $0) }.first
    }
}
