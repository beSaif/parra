import Foundation

enum Harness: String, CaseIterable {
    case claude = "Claude Code"
    case codex = "Codex"

    private var executable: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        }
    }

    var installMessage: String { "Install the " + rawValue + " CLI" }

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
