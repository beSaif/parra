import AppKit
import AVFoundation
import Security

/// The person's own OpenAI API key, kept in their Keychain.
enum OpenAIKey {
    private static let service = "Parra"
    private static let account = "OpenAI API key"
    private static var cached: String?

    /// Checked without reading the key, so macOS shows no Keychain prompt.
    static var exists: Bool {
        cached != nil || keychainItemExists(service: service, account: account)
    }

    /// Reads the key once per launch. An ad hoc rebuild may make macOS ask first.
    static func read() -> String? {
        if let cached { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        cached = key
        return key
    }

    static func save(_ key: String) -> Bool {
        remove()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Parra OpenAI API key",
            kSecValueData as String: Data(key.utf8)
        ]
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { return false }
        cached = key
        return true
    }

    static func remove() {
        cached = nil
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// One dictation through the OpenAI Realtime API. It connects when recording starts and streams audio
/// while the person talks, so letting go only has to commit the last moment of speech. If the live
/// connection fails, it uploads the whole recording to the file transcription endpoint instead.
final class OpenAIDictation: LiveDictation {
    let serviceName = "OpenAI"
    private static let liveModel = "gpt-live-transcribe"
    private static let fileModel = "gpt-transcribe"
    /// About 100 ms of 24 kHz PCM16, so each message carries a useful amount of audio.
    private static let chunkBytes = 4_800

    private let queue = DispatchQueue(label: "parra.openai-voice")
    private let key: String
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let resampler = Resampler()
    private var outbox: [String] = []
    private var sending = false
    private var configured = false
    private var committed = false
    private var liveFailed = false
    private var fallingBack = false
    private var closed = false
    /// Everything recorded, at 16 kHz, in case the live connection drops.
    private var recording = Data()
    /// Resampled audio not yet sent.
    private var unsent = Data()
    private var itemID: String?
    private var finished: [String: String] = [:]
    private var timeout: DispatchWorkItem?
    private var result: Result<String, Error>?
    private var waiting: [(Result<String, Error>) -> Void] = []

    init(key: String) {
        self.key = key
        var request = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!, timeoutInterval: 10)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("Parra/0.3", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
        socket = session.webSocketTask(with: request)
        queue.async {
            self.socket.resume()
            self.receive()
            self.send("""
            {"type":"session.update","session":{"type":"transcription","audio":{"input":{\
            "format":{"type":"audio/pcm","rate":24000},\
            "transcription":{"model":"\(Self.liveModel)"},\
            "turn_detection":null}}}}
            """)
        }
    }

    /// Adds 16 kHz mono PCM16 from the microphone.
    func append(_ chunk: Data) {
        queue.async {
            guard !self.committed, !self.closed else { return }
            self.recording.append(chunk)
            guard !self.liveFailed, let resampler = self.resampler else { return }
            self.unsent.append(resampler.convert(chunk))
            if self.configured, self.unsent.count >= Self.chunkBytes { self.flushAudio() }
        }
    }

    /// Recording is over: ask for the final transcript now, before any earlier dictation has pasted.
    func commit() {
        queue.async {
            guard !self.committed, !self.closed else { return }
            self.committed = true
            if let resampler = self.resampler { self.unsent.append(resampler.convert(Data(), ending: true)) }
            if self.liveFailed || self.resampler == nil { return self.fallBack() }
            if self.configured { self.sendCommit() }
            // Still connecting. Give it a moment, then upload the recording instead.
            self.startTimeout(after: self.configured ? 10 : 3)
        }
    }

    /// Delivers the transcript once it arrives, or right away if it already has.
    func result(_ completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            if let result = self.result { completion(result) } else { self.waiting.append(completion) }
        }
    }

    /// Drops a recording that won't be transcribed, closing the connection so nothing is billed.
    func cancel() {
        queue.async {
            self.timeout?.cancel()
            self.close()
            self.waiting.removeAll()
        }
    }

    // MARK: Live connection

    private func send(_ text: String) {
        outbox.append(text)
        pump()
    }

    /// Sends one message at a time, so audio always arrives in order.
    private func pump() {
        guard !sending, !closed, !liveFailed, !outbox.isEmpty else { return }
        sending = true
        socket.send(.string(outbox.removeFirst())) { error in
            self.queue.async {
                self.sending = false
                if let error { self.failLive("send: " + error.localizedDescription) } else { self.pump() }
            }
        }
    }

    private func flushAudio() {
        while !unsent.isEmpty {
            let end = min(unsent.count, Self.chunkBytes * 3)
            send("{\"type\":\"input_audio_buffer.append\",\"audio\":\"" + unsent.prefix(end).base64EncodedString() + "\"}")
            unsent.removeFirst(end)
        }
    }

    private func sendCommit() {
        flushAudio()
        send("{\"type\":\"input_audio_buffer.commit\"}")
    }

    private func receive() {
        socket.receive { message in
            self.queue.async {
                guard !self.closed, !self.liveFailed else { return }
                switch message {
                case .success(let frame):
                    self.handle(frame)
                    self.receive()
                case .failure(let error):
                    self.failLive("connection: " + error.localizedDescription)
                }
            }
        }
    }

    private struct Event: Decodable {
        let type: String
        let item_id: String?
        let transcript: String?
    }

    private func handle(_ frame: URLSessionWebSocketTask.Message) {
        let data: Data
        switch frame {
        case .data(let bytes): data = bytes
        case .string(let text): data = Data(text.utf8)
        @unknown default: return
        }
        guard let event = try? JSONDecoder().decode(Event.self, from: data) else { return }
        switch event.type {
        case "session.updated":
            guard !configured else { return }
            configured = true
            if committed {
                sendCommit()
                startTimeout(after: 10)
            } else {
                flushAudio()
            }
        case "input_audio_buffer.committed":
            itemID = event.item_id
            if let itemID, let text = finished[itemID] { deliver(.success(text)) }
        case "conversation.item.input_audio_transcription.completed":
            guard let id = event.item_id else { return }
            finished[id] = event.transcript ?? ""
            if id == itemID { deliver(.success(finished[id]!.trimmingCharacters(in: .whitespacesAndNewlines))) }
        case "conversation.item.input_audio_transcription.failed":
            if itemID == nil || event.item_id == itemID { failLive("transcription failed") }
        case "error":
            failLive(String(data: data, encoding: .utf8) ?? "error event")
        default:
            break
        }
    }

    private func startTimeout(after seconds: Double) {
        timeout?.cancel()
        let deadline = DispatchWorkItem { [weak self] in self?.failLive("timed out") }
        timeout = deadline
        queue.asyncAfter(deadline: .now() + seconds, execute: deadline)
    }

    /// The live path broke. Finish with an upload once recording ends.
    private func failLive(_ reason: String) {
        guard !liveFailed, result == nil, !closed else { return }
        liveFailed = true
        NSLog("Parra: OpenAI live transcription failed (%@); uploading the recording instead", reason)
        timeout?.cancel()
        socket.cancel(with: .goingAway, reason: nil)
        if committed { fallBack() }
    }

    private func fallBack() {
        guard !fallingBack, result == nil, !closed else { return }
        fallingBack = true
        OpenAIVoice.transcribeFile(recording, key: key, model: Self.fileModel) { result in
            self.queue.async { self.deliver(result) }
        }
    }

    private func deliver(_ result: Result<String, Error>) {
        guard self.result == nil else { return }
        self.result = result
        close()
        let waiting = self.waiting
        self.waiting.removeAll()
        for completion in waiting { completion(result) }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}

/// Turns Parra's 16 kHz recording into the 24 kHz audio the Realtime API takes. One per dictation,
/// so the filter carries over between chunks without clicks.
private final class Resampler {
    private let input: AVAudioFormat
    private let output: AVAudioFormat
    private let converter: AVAudioConverter

    init?() {
        guard let input = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.input = input
        self.output = output
        self.converter = converter
    }

    func convert(_ samples: Data, ending: Bool = false) -> Data {
        let frames = samples.count / 2
        var source: AVAudioPCMBuffer?
        if frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(frames)),
           let channel = buffer.int16ChannelData?.pointee {
            buffer.frameLength = AVAudioFrameCount(frames)
            samples.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { memcpy(channel, base, frames * 2) }
            }
            source = buffer
        }
        var converted = Data()
        while let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames * 3 / 2 + 512)) {
            let status = converter.convert(to: buffer, error: nil) { _, inputStatus in
                if let next = source {
                    source = nil
                    inputStatus.pointee = .haveData
                    return next
                }
                inputStatus.pointee = ending ? .endOfStream : .noDataNow
                return nil
            }
            if buffer.frameLength > 0, let channel = buffer.int16ChannelData?.pointee {
                converted.append(Data(bytes: channel, count: Int(buffer.frameLength) * 2))
            }
            if status != .haveData { break }
        }
        return converted
    }
}

enum OpenAIVoice {
    private struct Transcript: Decodable { let text: String }
    private struct Failure: Decodable {
        struct Detail: Decodable { let message: String? }
        let error: Detail?
    }

    /// Uploads a finished 16 kHz recording to the file transcription endpoint.
    static func transcribeFile(_ audio: Data, key: String, model: String,
                               completion: @escaping (Result<String, Error>) -> Void) {
        let boundary = "parra-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n".utf8)
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        CodexVoice.appendWAV(audio, to: &body)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Parra/0.3", forHTTPHeaderField: "User-Agent")
        request.httpBody = body
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            completion(Result {
                if let error { throw error }
                guard let response = response as? HTTPURLResponse else {
                    throw VoiceFailure("Unexpected response from OpenAI")
                }
                switch response.statusCode {
                case 200..<300:
                    guard let data, let result = try? JSONDecoder().decode(Transcript.self, from: data) else {
                        throw VoiceFailure("OpenAI returned an unreadable transcript")
                    }
                    return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                case 401:
                    throw VoiceFailure("OpenAI rejected your API key. Change it in Parra.")
                case 403:
                    throw VoiceFailure("Your OpenAI key can’t use " + model)
                case 429:
                    throw VoiceFailure("OpenAI rate limit or quota reached")
                default:
                    let message = data.flatMap { try? JSONDecoder().decode(Failure.self, from: $0) }?.error?.message
                    throw VoiceFailure(message.map { "OpenAI: " + $0 } ?? "OpenAI returned HTTP \(response.statusCode)")
                }
            })
        }.resume()
    }
}

/// A key field that accepts ⌘V and friends. Parra has no Edit menu to route them.
final class KeyField: NSSecureTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        let action: Selector?
        switch event.charactersIgnoringModifiers {
        case "v": action = #selector(NSText.paste(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "x": action = #selector(NSText.cut(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        case "z": action = Selector(("undo:"))
        default: action = nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}
