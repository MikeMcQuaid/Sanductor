import Foundation

/// Since macOS 26.6 a reboot can replace the sandbox login keychain's
/// empty password with the account password (webcoyote/sandvault#206).
/// sandvault's `configure` checks it only if Claude Code's credentials
/// have yet to move to the dedicated keychain.
enum KeychainHealth {
    /// An explicit password fails quietly. A credential lookup can
    /// prompt, so only ask a keychain that we have unlocked.
    static let probe = """
    legacy="${HOME}/Library/Keychains/login.keychain-db"; \
    own="${HOME}/Library/Keychains/sandvault.keychain-db"; \
    if [[ -f "${own}" ]]; then \
      security unlock-keychain -p '' "${own}" &>/dev/null || { echo sandvault-locked; exit 0; }; \
    else own=''; fi; \
    [[ -f "${legacy}" ]] || { echo no-legacy; exit 0; }; \
    security unlock-keychain -p '' "${legacy}" &>/dev/null && { echo legacy-opens; exit 0; }; \
    [[ -n "${own}" ]] && \
    security find-generic-password -a "${USER}" -s 'Claude Code-credentials' "${own}" &>/dev/null \
    && { echo migrated; exit 0; }; \
    echo legacy-locked
    """

    /// Only a failed unlock needs advice. A failed launch says nothing about a keychain.
    static func advice(from output: String, sandboxUser: String, sandboxHome: String) -> String? {
        let name: String
        switch output.split(separator: "\n").last?.trimmingCharacters(in: .whitespaces) {
        case "sandvault-locked":
            name = "sandvault"

        case "legacy-locked":
            name = "login"

        default:
            return nil
        }

        let keychain = sandboxHome + "/Library/Keychains/" + name + ".keychain-db"
        return "Sanductor could not unlock `" + keychain + "` with sandvault’s usual empty password. "
            + "In Terminal, run `sv build --rebuild` and recheck. If it still fails, move only this sandbox "
            + "keychain aside with `sudo --user=" + sandboxUser + " /bin/zsh -c 'mv -nv "
            + keychain + "{,.backup.$(uuidgen)}'`. "
            + "Run `sv codex` or `sv claude` and sign in again if needed. "
            + "Keep the backup and never reset or remove your normal account’s keychain."
    }
}
