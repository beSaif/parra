import Foundation
import Security
import CryptoKit

protocol TranscriptionHarness {
    func transcribe(_ audio: Data, completion: @escaping (Result<String, Error>) -> Void)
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

    private static var environmentToken: String? {
        ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Where Claude Code keeps its sign-in: a Keychain item, or a file when the Keychain has none.
    private static var store: (service: String, file: URL) {
        let customDirectory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let directory = customDirectory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
        let suffix = customDirectory.map {
            "-" + SHA256.hash(data: Data($0.precomposedStringWithCanonicalMapping.utf8))
                .prefix(4).map { String(format: "%02x", $0) }.joined()
        } ?? ""
        return ("Claude Code-credentials" + suffix, URL(fileURLWithPath: directory).appendingPathComponent(".credentials.json"))
    }

    /// Whether Claude Code has a sign-in to use. Doesn't read it, so macOS asks for no Keychain access.
    static var hasSignIn: Bool {
        if environmentToken != nil { return true }
        let store = self.store
        return keychainItemExists(service: store.service, account: NSUserName())
            || FileManager.default.fileExists(atPath: store.file.path)
    }

    private func token() throws -> String {
        if let token = Self.environmentToken { return token }
        let store = Self.store
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: NSUserName(),
            kSecAttrService as String: store.service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let data = status == errSecSuccess ? result as? Data : try? Data(contentsOf: store.file)
        guard let data, let credentials = try? JSONDecoder().decode(Credentials.self, from: data),
              let oauth = credentials.claudeAiOauth, !oauth.accessToken.isEmpty else {
            throw VoiceFailure("Sign in with claude auth login")
        }
        if let expiry = oauth.expiresAt, expiry <= Date().timeIntervalSince1970 * 1_000 {
            throw VoiceFailure("Open Claude Code to renew your sign-in")
        }
        return oauth.accessToken
    }

    func transcribe(_ audio: Data, completion: @escaping (Result<String, Error>) -> Void) {
        let token: String
        do { token = try self.token() }
        catch { completion(.failure(error)); return }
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
        let stream = VoiceStream(session: session, socket: session.webSocketTask(with: request), audio: audio, completion: completion)
        stream.start()
    }
}

private final class VoiceStream {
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

    private let queue = DispatchQueue(label: "parra.claude-voice")
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let audio: Data
    private var completion: ((Result<String, Error>) -> Void)?
    private var timeout: DispatchWorkItem?
    private var finishing = false
    private var segments: [String] = []
    private var partial = ""

    init(session: URLSession, socket: URLSessionWebSocketTask, audio: Data,
         completion: @escaping (Result<String, Error>) -> Void) {
        self.session = session
        self.socket = socket
        self.audio = audio
        self.completion = completion
    }

    func start() {
        queue.async {
            self.socket.resume()
            self.receive()
            let deadline = DispatchWorkItem { [weak self] in
                self?.finish(.failure(VoiceFailure("Claude Voice timed out")))
            }
            self.timeout = deadline
            self.queue.asyncAfter(deadline: .now() + 30, execute: deadline)
            self.send(.string("{\"type\":\"KeepAlive\"}")) { self.sendAudio(from: 0) }
        }
    }

    private func send(_ message: URLSessionWebSocketTask.Message, then: @escaping () -> Void) {
        socket.send(message) { error in
            self.queue.async {
                guard self.completion != nil else { return }
                if let error { self.finish(.failure(error)) }
                else { then() }
            }
        }
    }

    private func sendAudio(from offset: Int) {
        if offset < audio.count {
            let end = min(offset + 3_200, audio.count)
            send(.data(audio[offset..<end])) { self.sendAudio(from: end) }
            return
        }
        finishing = true
        send(.string("{\"type\":\"CloseStream\"}")) {
            self.timeout?.cancel()
            let deadline = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.finish(.success(self.transcript()))
            }
            self.timeout = deadline
            self.queue.asyncAfter(deadline: .now() + 5, execute: deadline)
        }
    }

    private func receive() {
        socket.receive { result in
            self.queue.async {
                guard self.completion != nil else { return }
                switch result {
                case .success(let frame):
                    self.handle(frame)
                    if self.completion != nil { self.receive() }
                case .failure(let error):
                    if self.finishing, self.socket.closeCode == .normalClosure {
                        self.finish(.success(self.transcript()))
                    } else {
                        self.finish(.failure(error))
                    }
                }
            }
        }
    }

    private func handle(_ frame: URLSessionWebSocketTask.Message) {
        let data: Data
        switch frame {
        case .data(let bytes): data = bytes
        case .string(let text): data = Data(text.utf8)
        @unknown default: return
        }
        guard let message = try? JSONDecoder().decode(Message.self, from: data) else { return }
        switch message.type {
        case "TranscriptText", "TranscriptInterim":
            if let text = message.data, !text.isEmpty { partial = text }
        case "TranscriptEndpoint":
            if !partial.isEmpty { segments.append(partial) }
            partial = ""
            if finishing { finish(.success(transcript())) }
        case "TranscriptError", "error":
            finish(.failure(VoiceFailure("Claude Voice rejected the recording")))
        default: break
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let completion else { return }
        self.completion = nil
        timeout?.cancel()
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        completion(result)
    }

    private func transcript() -> String {
        (segments + [partial]).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
