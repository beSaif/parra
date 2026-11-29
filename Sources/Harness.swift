import Foundation
import Security

enum Harness: String, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"

    enum Readiness { case notInstalled, signedOut, ready }

    private var executable: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        }
    }

    var installMessage: String { "Install the " + rawValue + " CLI" }

    /// The official installer, to paste into Terminal.
    var installCommand: String {
        switch self {
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex: return "curl -fsSL https://chatgpt.com/codex/install.sh | sh"
        }
    }

    var signInCommand: String {
        switch self {
        case .claude: return "claude auth login"
        case .codex: return "codex login"
        }
    }

    /// Which account the harness signs in with.
    var account: String {
        switch self {
        case .claude: return "with your Claude subscription"
        case .codex: return "with your ChatGPT account"
        }
    }

    /// Checked without reading any credentials, so it's safe to poll.
    var readiness: Readiness {
        guard isInstalled else { return .notInstalled }
        switch self {
        case .claude: return ClaudeVoice.hasSignIn ? .ready : .signedOut
        case .codex: return CodexVoice.hasSignIn ? .ready : .signedOut
        }
    }

    var isInstalled: Bool {
        let environment = ProcessInfo.processInfo.environment
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        var bins = (environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }
        // Finder-launched apps usually inherit a shorter PATH than the shell.
        bins += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        bins += [".local/bin", ".npm-global/bin", ".bun/bin", ".volta/bin"].map {
            home.appendingPathComponent($0, isDirectory: true)
        }
        let nvm = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        if let versions = try? files.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil) {
            bins += versions.map { $0.appendingPathComponent("bin", isDirectory: true) }
        }
        return bins.contains { bin in
            let path = bin.appendingPathComponent(executable).path
            var isDirectory: ObjCBool = false
            return files.fileExists(atPath: path, isDirectory: &isDirectory)
                && !isDirectory.boolValue && files.isExecutableFile(atPath: path)
        }
    }

    var provider: any TranscriptionHarness {
        switch self {
        case .claude: return ClaudeVoice()
        case .codex: return CodexVoice()
        }
    }
}

/// Whether a generic Keychain item exists. It asks for no data, so macOS shows no access prompt.
func keychainItemExists(service: String, account: String) -> Bool {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecMatchLimit as String: kSecMatchLimitOne
    ]
    return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
}
