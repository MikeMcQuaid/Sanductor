import Foundation
import Security

/// Named prompt values stored in the host user's Keychain.
public enum PromptSecrets {
    // MARK: Public

    /// Settings needs only account names, also for items created with the security command.
    @concurrent
    public static func names() async throws -> [String] {
        try Set(keychain.attributes().compactMap { $0[kSecAttrAccount as String] as? String })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Adding refuses collisions. Replacing changes only an existing account.
    @concurrent
    public static func save(name: String, value: String, replacing: Bool) async throws {
        guard replacing || isIdentifier(name) else {
            throw SessionServiceError("Use letters, digits and underscores. Start with a letter or underscore.")
        }
        guard value.isEmpty == false, value.utf8.contains(0) == false else {
            throw SessionServiceError("Enter a non-empty value without a null character.")
        }

        var request = keychain.query(name)
        let data = Data(value.utf8)
        if replacing {
            let replacement = [kSecValueData as String: data] as CFDictionary
            try KeychainPasswords.check(SecItemUpdate(request as CFDictionary, replacement))
        } else {
            request[kSecValueData as String] = data
            try KeychainPasswords.check(SecItemAdd(request as CFDictionary, nil))
        }
    }

    /// Delete just this account from the Sanductor Keychain service.
    @concurrent
    public static func remove(name: String) async throws {
        try keychain.remove(name)
    }

    /// A reference ready to copy into a prompt. Older names can contain spaces.
    public static func reference(_ name: String) -> String {
        if isIdentifier(name) {
            "$" + name
        } else {
            "${" + name + "}"
        }
    }

    /// Matches only complete references to configured names, without retrieving values.
    public static func referenceRanges(in text: String, names: Set<String>) -> [Range<String.Index>] {
        guard names.isEmpty == false else {
            return []
        }

        return text.matches(of: referencePattern).compactMap { match in
            names.contains(String(match.1 ?? match.2 ?? "")) ? match.range : nil
        }
    }

    // MARK: Internal

    /// Only original matches are replaced. Unconfigured shell variables stay literal.
    @concurrent
    static func expand(_ template: String, read: @Sendable (String) throws -> String?) async throws -> String {
        var resolved = [String: String]()
        return try template.replacing(referencePattern) { match in
            let name = String(match.1 ?? match.2 ?? "")
            if let value = resolved[name] {
                return value
            }
            let value = try read(name)
            if let value {
                resolved[name] = value
                return value
            }
            return String(match.output.0)
        }
    }

    static func read(_ name: String) throws -> String? {
        try keychain.read(name)?.value
    }

    // MARK: Private

    private static let keychain: KeychainPasswords = .init(service: "SanductorPromptReport")

    // swiftlint:disable:next large_tuple - Regex supplies the whole match and one capture for each spelling.
    private static var referencePattern: Regex<(Substring, Substring?, Substring?)> {
        /\$\{([^{}$\r\n]+)\}|\$([A-Za-z_][A-Za-z_0-9]*)/
    }

    private static func isIdentifier(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z_0-9]*/) != nil
    }
}
