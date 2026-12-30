import CryptoKit
import Foundation

/// The token form shared by the Mac app and the host's github-token-url script.
enum RepositoryTokenForm {
    // MARK: Internal

    static func url(from output: String, for repository: String) -> URL? {
        let address = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.hasPrefix("https://github.com/settings/personal-access-tokens/new?"),
              var form = URLComponents(string: address), form.fragment == nil,
              // sandvault 2.2 also requests Dependabot alerts, which Sanductor doesn't need.
              let items = form.queryItems?.filter({ $0 != URLQueryItem(name: "vulnerability_alerts", value: "read") }),
              items.filter({ $0.name == "target_name" }).map(\.value) == [String(repository.prefix { $0 != "/" })],
              items.filter({ $0.name == "expires_in" }).map(\.value) == ["30"],
              items.allSatisfy({ item in
                  ["name", "description", "target_name", "expires_in"].contains(item.name)
                      || (["actions", "contents", "issues", "pull_requests", "statuses"].contains(item.name)
                          && item.value == "read")
              })
        else {
            return nil
        }

        form.queryItems = items.filter { $0.name != "name" && $0.name != "description" } + [
            URLQueryItem(name: "name", value: tokenName(for: repository)),
            URLQueryItem(
                name: "description",
                value: "Lets Sanductor agents working on " + repository
                    + " read code, issues, pull requests and CI results in the selected repositories.",
            ),
        ]
        return form.url
    }

    // MARK: Private

    private static func tokenName(for repository: String) -> String {
        let prefix = "Sanductor "
        let maximumLength = 40
        if prefix.count + repository.count <= maximumLength {
            return prefix + repository
        }

        // Keep the repository visible and distinguish similar names under GitHub's limit.
        let digestBytes = 4
        let digest = SHA256.hash(data: Data(repository.lowercased().utf8)).prefix(digestBytes)
        let suffix = "-" + digest.map { unsafe String(format: "%02x", $0) }.joined()
        let slug = repository.split(separator: "/").last ?? ""
        return prefix + slug.prefix(maximumLength - prefix.count - suffix.count) + suffix
    }
}
