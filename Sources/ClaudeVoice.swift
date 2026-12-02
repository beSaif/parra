import Foundation
import Security
import CryptoKit

protocol TranscriptionHarness {
    func transcribe(_ audio: Data, completion: @escaping (Result<String, Error>) -> Void)
}

/// A dictation that connects when recording starts and hears the audio as it's recorded.
protocol LiveDictation: AnyObject {
    var serviceName: String { get }
    /// Adds 16 kHz mono PCM16 from the microphone.
    func append(_ chunk: Data)
    /// Recording is over: ask for the final transcript.
    func commit()
    /// Delivers the transcript once it arrives, or right away if it already has.
    func result(_ completion: @escaping (Result<String, Error>) -> Void)
    /// Drops a recording that won't be transcribed.
    func cancel()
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

    fileprivate func token() throws -> String {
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

    /// Sends a finished recording in one go. Used when a live dictation's connection drops.
    func transcribe(_ audio: Data, completion: @escaping (Result<String, Error>) -> Void) {
        let queue = DispatchQueue(label: "parra.claude-voice")
        queue.async {
            let stream: VoiceStream
            do { stream = try VoiceStream(token: self.token(), live: false, queue: queue, completion: completion) }
            catch { return completion(.failure(error)) }
            stream.send(audio)
            stream.close()
        }
    }
}

/// One dictation through Claude Code's voice service. Like Claude Code, it streams audio while the
/// person talks, so when they let go the service has already heard nearly all of it. If the
/// connection drops, it sends the whole recording again on a new one once recording ends.
final class ClaudeDictation: LiveDictation {
    let serviceName = Harness.claude.rawValue
    private let queue = DispatchQueue(label: "parra.claude-dictation")
    private var stream: VoiceStream?
    private var recording = Data()
    private var committed = false
    private var liveFailed = false
    private var fallingBack = false
    private var result: Result<String, Error>?
    private var waiting: [(Result<String, Error>) -> Void] = []

    init() {
        queue.async {
            do {
                self.stream = try VoiceStream(token: ClaudeVoice().token(), live: true, queue: self.queue) { result in
                    if case .failure(let error) = result { self.failLive(error) } else { self.deliver(result) }
                }
            } catch {
                self.liveFailed = true
            }
        }
    }

    func append(_ chunk: Data) {
        queue.async {
            guard !self.committed, self.result == nil else { return }
            self.recording.append(chunk)
            if !self.liveFailed { self.stream?.send(chunk) }
        }
    }

    func commit() {
        queue.async {
            guard !self.committed, self.result == nil else { return }
            self.committed = true
            if self.liveFailed { self.fallBack() } else { self.stream?.close() }
        }
    }

    func result(_ completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            if let result = self.result { completion(result) } else { self.waiting.append(completion) }
        }
    }

    func cancel() {
        queue.async {
            self.stream?.cancel()
            self.stream = nil
            self.waiting.removeAll()
            self.result = .failure(VoiceFailure("Cancelled"))
        }
    }

    private func failLive(_ error: Error) {
        guard !liveFailed, result == nil else { return }
        liveFailed = true
        NSLog("Parra: Claude Voice live stream failed (%@); sending the recording again", error.localizedDescription)
        stream = nil
        if committed { fallBack() }
    }

    private func fallBack() {
        guard !fallingBack, result == nil else { return }
        fallingBack = true
        ClaudeVoice().transcribe(recording) { result in
            self.queue.async { self.deliver(result) }
        }
    }

    private func deliver(_ result: Result<String, Error>) {
        guard self.result == nil else { return }
        self.result = result
        stream = nil
        let waiting = self.waiting
        self.waiting.removeAll()
        for completion in waiting { completion(result) }
    }
}

/// One connection to Claude Code's voice service. All of its work runs on `queue`.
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

    private let queue: DispatchQueue
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    /// Whether audio arrives as it's recorded. If so, the service has caught up by the time
    /// recording ends, and the first endpoint after CloseStream marks the end, as in Claude Code.
    /// A finished recording sent in one go is far ahead of the service, so an endpoint then may
    /// only be a pause between sentences.
    private let live: Bool
    private var completion: ((Result<String, Error>) -> Void)?
    private var outbox: [URLSessionWebSocketTask.Message] = []
    private var sending = false
    private var closing = false
    private var closed = false
    private var timeout: DispatchWorkItem?
    private var idle: DispatchWorkItem?
    private var segments: [String] = []
    private var partial = ""

    init(token: String, live: Bool, queue: DispatchQueue, completion: @escaping (Result<String, Error>) -> Void) {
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
        session = URLSession(configuration: configuration)
        socket = session.webSocketTask(with: request)
        self.queue = queue
        self.live = live
        self.completion = completion
        socket.resume()
        receive()
        enqueue(.string("{\"type\":\"KeepAlive\"}"))
    }

    /// Queues 16 kHz mono PCM16, sent in 100 ms messages.
    func send(_ audio: Data) {
        guard !closing else { return }
        var offset = audio.startIndex
        while offset < audio.endIndex {
            let end = min(offset + 3_200, audio.endIndex)
            enqueue(.data(audio[offset..<end]))
            offset = end
        }
    }

    /// No more audio: ask for the rest of the transcript.
    func close() {
        guard !closing else { return }
        closing = true
        enqueue(.string("{\"type\":\"CloseStream\"}"))
    }

    func cancel() {
        guard completion != nil else { return }
        completion = nil
        shutDown()
    }

    private func enqueue(_ message: URLSessionWebSocketTask.Message) {
        outbox.append(message)
        pump()
    }

    /// Sends one message at a time, so audio always arrives in order.
    private func pump() {
        guard !sending, completion != nil, !outbox.isEmpty else { return }
        sending = true
        let message = outbox.removeFirst()
        socket.send(message) { error in
            self.queue.async {
                self.sending = false
                guard self.completion != nil else { return }
                if let error { return self.finish(.failure(error)) }
                if self.closing, self.outbox.isEmpty, !self.closed {
                    self.closed = true
                    self.closeSent()
                }
                self.pump()
            }
        }
    }

    /// CloseStream is out. Wait for the transcript to settle, but not forever.
    private func closeSent() {
        if live {
            // Claude Code's limits: give up after 1.5 s if nothing more arrives, or 5 s in all.
            startTimeout(after: 5)
            startIdleTimeout(after: 1.5)
        } else {
            // The service may still be working through the recording. Wait until it goes quiet.
            startTimeout(after: 30)
            startIdleTimeout(after: 3)
        }
    }

    private func startIdleTimeout(after seconds: Double) {
        idle?.cancel()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(.success(self.transcript()))
        }
        idle = deadline
        queue.asyncAfter(deadline: .now() + seconds, execute: deadline)
    }

    private func startTimeout(after seconds: Double) {
        timeout?.cancel()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(.success(self.transcript()))
        }
        timeout = deadline
        queue.asyncAfter(deadline: .now() + seconds, execute: deadline)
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
                    if self.closed, self.socket.closeCode == .normalClosure {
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
            if closed {
                // Still transcribing. Claude Code stops its 1.5 s wait here; a recording sent
                // in one go restarts its quiet period instead.
                if live { idle?.cancel() } else { startIdleTimeout(after: 3) }
            }
        case "TranscriptEndpoint":
            if !partial.isEmpty { segments.append(partial) }
            partial = ""
            if closed {
                if live { finish(.success(transcript())) } else { startIdleTimeout(after: 3) }
            }
        case "TranscriptError", "error":
            finish(.failure(VoiceFailure("Claude Voice rejected the recording")))
        default: break
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let completion else { return }
        self.completion = nil
        shutDown()
        completion(result)
    }

    private func shutDown() {
        timeout?.cancel()
        idle?.cancel()
        outbox.removeAll()
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    private func transcript() -> String {
        (segments + [partial]).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
