import SanductorData
import SanductorDomain
import SanductorInterface
import SwiftUI

// MARK: - PromptSecretNames

/// The names used by prompt editors and previews. Values are read only for delivery.
@preconcurrency
@Observable
public final class PromptSecretNames {
    // MARK: Lifecycle

    deinit {
        // The shared list lives for the app's lifetime.
    }

    // MARK: Public

    /// Shares the name list across open prompt surfaces.
    public static let shared: PromptSecretNames = .init()

    /// Configured names, including legacy names in braced references.
    public private(set) var names: Set<String> = []

    /// Loads account names without requesting the Keychain items' data.
    @discardableResult
    public func reload() async throws -> [String] {
        let accounts = try await PromptSecrets.names()
        let latest = Set(accounts)
        if names != latest {
            names = latest
        }
        return accounts
    }
}

// MARK: - PromptTextStyle

/// Marks references that the corresponding prompt will actually substitute.
public struct PromptTextStyle: DynamicProperty {
    // MARK: Lifecycle

    /// Observes the configured code font.
    public init() {
        // CodeStyle supplies the current font.
    }

    // MARK: Public

    /// Preserves literal text and assigns the code font only to active references.
    public func formatted(_ text: String, template: BuiltInPrompt? = nil) -> AttributedString {
        var result = AttributedString(text)
        let fields = template?.fieldRanges(in: text) ?? []
        let acceptsSecrets = template.map { [.localReview, .localFix, .remoteFix, .commit].contains($0) } ?? true
        let secrets = acceptsSecrets
            ? PromptSecrets.referenceRanges(in: text, names: PromptSecretNames.shared.names) : []
        for range in fields + secrets {
            if let start = AttributedString.Index(range.lowerBound, within: result),
               let end = AttributedString.Index(range.upperBound, within: result)
            {
                result[start ..< end].font = codeStyle.font
            }
        }
        return result
    }

    /// Keeps display attributes out of the editable draft and its saved text.
    public func editing(_ text: Binding<String>, template: BuiltInPrompt? = nil) -> Binding<AttributedString> {
        Binding(
            get: { formatted(text.wrappedValue, template: template) },
            set: { text.wrappedValue = String($0.characters) },
        )
    }

    // MARK: Private

    private var codeStyle: CodeStyle = .init()
}

public extension View {
    /// Reads names once when a surface starts showing prompt references.
    func loadPromptSecretNames(when needed: Bool = true) -> some View {
        task(id: needed) {
            if needed {
                _ = try? await PromptSecretNames.shared.reload()
            }
        }
    }
}
