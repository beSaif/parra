import Foundation
import Security
import CryptoKit

struct CodexVoice: TranscriptionHarness {
    private struct Credentials: Decodable {
        struct Tokens: Decodable {
            let access_token: String
            let account_id: String?
        }
        let auth_mode: String?
        let tokens: Tokens?
    }

    private struct Transcript: Decodable {
        let text: String
    }

    private static var home: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    private static func keychainAccount(for home: URL) -> String {
        let hash = SHA256.hash(data: Data(home.resolvingSymlinksInPath().path.utf8))
        return "cli|" + hash.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The ChatGPT tokens in a Codex auth record, or nil for an API-key login.
    private static func chatGPTTokens(in data: Data) -> Credentials.Tokens? {
        guard let auth = try? JSONDecoder().decode(Credentials.self, from: data),
              auth.auth_mode == nil || auth.auth_mode == "chatgpt" || auth.auth_mode == "chatgptAuthTokens",
              let tokens = auth.tokens, !tokens.access_token.isEmpty else { return nil }
        return tokens
    }

    /// Whether Codex has a ChatGPT sign-in. Reads the auth file but never the Keychain item, so macOS asks for no access.
    static var hasSignIn: Bool {
        let home = self.home
        if let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")) {
            return chatGPTTokens(in: data) != nil
        }
        return keychainItemExists(service: "Codex Auth", account: keychainAccount(for: home))
    }

    private func credentials() throws -> Credentials.Tokens {
        let home = Self.home
        let file = home.appendingPathComponent("auth.json")
        let data: Data
        if let fileData = try? Data(contentsOf: file) {
            data = fileData
        } else {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Codex Auth",
                kSecAttrAccount as String: Self.keychainAccount(for: home),
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let keychainData = result as? Data else {
                throw VoiceFailure("Sign in with ChatGPT using codex login")
            }
            data = keychainData
        }
        guard let tokens = Self.chatGPTTokens(in: data) else {
            throw VoiceFailure("Sign in with ChatGPT using codex login")
        }
        return tokens
    }

    func transcribe(_ audio: Data, completion: @escaping (Result<String, Error>) -> Void) {
        let tokens: Credentials.Tokens
        do { tokens = try credentials() }
        catch { completion(.failure(error)); return }
        let request = Self.request(audio: audio, token: tokens.access_token, accountID: tokens.account_id)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }
            completion(Result {
                if let error { throw error }
                return try Self.transcript(data: data, response: response)
            })
        }.resume()
    }

    private static func transcript(data: Data?, response: URLResponse?) throws -> String {
        guard let response = response as? HTTPURLResponse else {
            throw VoiceFailure("Unexpected response from Codex Voice")
        }
        switch response.statusCode {
        case 200..<300:
            guard let data, let result = try? JSONDecoder().decode(Transcript.self, from: data) else {
                throw VoiceFailure("Codex Voice returned an unreadable transcript")
            }
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case 401:
            throw VoiceFailure("Renew your ChatGPT sign-in with codex login")
        case 403:
            throw VoiceFailure("Codex Voice access was denied")
        case 429:
            throw VoiceFailure("Codex Voice is rate limited. Try again shortly.")
        default:
            throw VoiceFailure("Codex Voice returned HTTP \(response.statusCode)")
        }
    }

    static func request(audio: Data, token: String, accountID: String?) -> URLRequest {
        let boundary = "parra-" + UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        appendWAV(audio, to: &body)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/transcribe")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Codex Desktop", forHTTPHeaderField: "originator")
        request.setValue("Parra/0.2", forHTTPHeaderField: "User-Agent")
        if let accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        request.httpBody = body
        return request
    }

    private static func appendWAV(_ audio: Data, to output: inout Data) {
        func appendInteger<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { output.append(contentsOf: $0) }
        }
        output.append(contentsOf: "RIFF".utf8)
        appendInteger(UInt32(36 + audio.count))
        output.append(contentsOf: "WAVEfmt ".utf8)
        appendInteger(UInt32(16))
        appendInteger(UInt16(1)) // PCM
        appendInteger(UInt16(1)) // Mono
        appendInteger(UInt32(16_000))
        appendInteger(UInt32(32_000))
        appendInteger(UInt16(2)) // Bytes per frame
        appendInteger(UInt16(16))
        output.append(contentsOf: "data".utf8)
        appendInteger(UInt32(audio.count))
        output.append(audio)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
