import Foundation
import Security
import CryptoKit

protocol TranscriptionHarness {
    func transcribe(_ audio: Data) async throws -> String
}

struct VoiceFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ClaudeVoice: TranscriptionHarness {
    private struct Credentials: Decodable {
        struct OAuth: Decodable {
            let accessToken: String
            let expiresAt: Double?
        }
        let claudeAiOauth: OAuth?
    }

    private func token() throws -> String {
        let env = ProcessInfo.processInfo.environment
        if let token = env["CLAUDE_CODE_OAUTH_TOKEN"], !token.isEmpty { return token }
        let customDirectory = env["CLAUDE_CONFIG_DIR"]
        let directory = customDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        let suffix = customDirectory.map {
            "-" + SHA256.hash(data: Data($0.precomposedStringWithCanonicalMapping.utf8))
                .prefix(4).map { String(format: "%02x", $0) }.joined()
        } ?? ""
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: NSUserName(),
            kSecAttrService as String: "Claude Code-credentials" + suffix,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let file = URL(fileURLWithPath: directory).appendingPathComponent(".credentials.json")
        let data = status == errSecSuccess ? result as? Data : try? Data(contentsOf: file)
        guard let data, let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
              let oauth = credentials.claudeAiOauth, !oauth.accessToken.isEmpty else {
            throw VoiceFailure("Sign in with claude auth login")
        }
        if let expiry = oauth.expiresAt, expiry <= Date().timeIntervalSince1970 * 1_000 {
            throw VoiceFailure("Open Claude Code to renew your sign-in")
        }
        return oauth.accessToken
    }

    func transcribe(_ audio: Data) async throws -> String {
        let token = try token()
        var url = URLComponents()
        url.scheme = "wss"
        url.host = "api.anthropic.com"
        url.path = "/api/ws/speech_to_text/voice_stream"
        url.queryItems = [
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: "16000"),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "endpointing_ms", value: "300"),
            URLQueryItem(name: "utterance_end_ms", value: "1000"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "use_conversation_engine", value: "true")
        ]
        var request = URLRequest(url: url.url!, timeoutInterval: 12)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("Parra/0.1", forHTTPHeaderField: "User-Agent")
        request.setValue("cli", forHTTPHeaderField: "x-app")
        request.setValue("macOS", forHTTPHeaderField: "anthropic-client-platform")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        let socket = session.webSocketTask(with: request)
        defer {
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        socket.resume()
        let state = VoiceStream(socket: socket)
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await state.send(audio)
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return await state.transcript()
            }
            group.addTask { try await state.receive() }
            defer {
                socket.cancel(with: .goingAway, reason: nil)
                group.cancelAll()
            }
            return try await group.next() ?? ""
        }
    }
}

private actor VoiceStream {
    private struct Message: Decodable {
        let type: String
        let data: String?
        private enum CodingKeys: String, CodingKey { case type, data }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            type = try fields.decode(String.self, forKey: .type)
            data = try? fields.decode(String.self, forKey: .data)
        }
    }

    private let socket: URLSessionWebSocketTask
    private var finishing = false
    private var segments: [String] = []
    private var partial = ""

    init(socket: URLSessionWebSocketTask) { self.socket = socket }

    func send(_ audio: Data) async throws {
        try await socket.send(.string("{\"type\":\"KeepAlive\"}"))
        for offset in stride(from: 0, to: audio.count, by: 3_200) {
            try Task.checkCancellation()
            try await socket.send(.data(audio[offset..<min(offset + 3_200, audio.count)]))
        }
        finishing = true
        try await socket.send(.string("{\"type\":\"CloseStream\"}"))
    }

    func receive() async throws -> String {
        while true {
            let frame: URLSessionWebSocketTask.Message
            do {
                frame = try await socket.receive()
            } catch {
                if finishing, socket.closeCode == .normalClosure { return transcript() }
                throw error
            }
            let data: Data
            switch frame {
            case .data(let bytes): data = bytes
            case .string(let text): data = Data(text.utf8)
            @unknown default: continue
            }
            guard let message = try? JSONDecoder().decode(Message.self, from: data) else { continue }
            switch message.type {
            case "TranscriptText", "TranscriptInterim":
                if let text = message.data, !text.isEmpty { partial = text }
            case "TranscriptEndpoint":
                if !partial.isEmpty { segments.append(partial) }
                partial = ""
                if finishing { return transcript() }
            case "TranscriptError", "error":
                throw VoiceFailure("Claude Voice rejected the recording")
            default: break
            }
        }
    }

    func transcript() -> String {
        (segments + [partial]).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
