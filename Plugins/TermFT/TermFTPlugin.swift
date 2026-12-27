import Foundation
import os
import SwiftUI
import TypeWhisperPluginSDK

@objc(TermFTPlugin)
final class TermFTPlugin: NSObject, LiveTranscriptionCapablePlugin,
    DictionaryTermsCapabilityProviding, DictionaryTermsBudgetProviding,
    TranscriptPreviewFallbackPolicyProviding {
    static let pluginId = "com.soraliu.termft"
    static let pluginName = "TermFT"
    static let model = "termft-1.7b"

    let providerId = "termft"
    let providerDisplayName = TermFTPlugin.pluginName
    let selectedModelId: String? = TermFTPlugin.model
    var transcriptionModels: [PluginModelInfo] {
        [.init(id: Self.model, displayName: Self.model, languageCount: 2)]
    }
    func selectModel(_ modelId: String) {}
    let supportsTranslation = false
    let supportsStreaming = true
    let supportedLanguages = ["zh", "en"]
    let allowsTranscriptPreviewFallback = false
    let dictionaryTermsSupport = DictionaryTermsSupport.supported
    let dictionaryTermsBudget = DictionaryTermsBudget(maxTotalChars: 1024)

    private let configuration = OSAllocatedUnfairLock<Configuration?>(initialState: nil)
    var isConfigured: Bool { configuration.withLock { $0 != nil } }
    func activate(host: HostServices) {
        let config = try? Configuration(host: host)
        configuration.withLock { $0 = config }
    }
    func deactivate() { configuration.withLock { $0 = nil } }

    @MainActor var settingsView: AnyView? {
        AnyView(Form {
            LabeledContent("Model", value: Self.model)
            LabeledContent("Connection", value: "HTTPS · Private CA")
            LabeledContent("Language", value: "Automatic (Chinese and English)")
            LabeledContent("Configuration", value: isConfigured ? "Ready" : "Check endpoint, CA and Keychain")
        })
    }

    func transcribe(audio: AudioData, language: String?, translate: Bool, prompt: String?) async throws -> PluginTranscriptionResult {
        let (config, prompt) = try options(translate, prompt)
        var request = config.request("v1/audio/transcriptions")
        let boundary = UUID().uuidString
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("model", Self.model)
        if let language { field("language", language) }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(audio.wavData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        request.httpBody = body
        return try await config.send(request)
    }

    func createLiveTranscriptionSession(
        language: String?, translate: Bool, prompt: String?,
        onProgress: @Sendable @escaping (String) -> Bool
    ) async throws -> any LiveTranscriptionSession {
        let (config, prompt) = try options(translate, prompt)
        var request = config.request("v1/audio/transcriptions/realtime")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.model, forHTTPHeaderField: "X-Voice-Model")
        request.setValue(language, forHTTPHeaderField: "X-Voice-Language")
        if !prompt.isEmpty {
            request.setValue(Data(prompt.utf8).base64EncodedString(), forHTTPHeaderField: "X-Voice-Prompt")
        }
        return try LiveSession(config: config, request: request)
    }

    private func options(_ translate: Bool, _ prompt: String?) throws -> (Configuration, String) {
        guard let config = configuration.withLock({ $0 }) else { throw PluginTranscriptionError.notConfigured }
        guard !translate else { throw PluginTranscriptionError.apiError("TermFT does not translate.") }
        var result = ""
        for term in PluginDictionaryTerms.terms(fromPrompt: prompt) where !term.contains("\0") {
            let candidate = result.isEmpty ? term : result + ", " + term
            if candidate.utf8.count <= 1024 { result = candidate }
        }
        return (config, result)
    }
}

private struct Configuration: Sendable {
    let endpoint: URL
    let ca: SecCertificate
    let key: String

    init(host: HostServices) throws {
        let directory = host.pluginDataDirectory
        let origin = try String(contentsOf: directory.appending(path: "endpoint.txt"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let der = try Data(contentsOf: directory.appending(path: "ca.der"))
        guard let endpoint = URL(string: origin), endpoint.scheme == "https",
              let name = endpoint.host, !name.isEmpty, endpoint.user == nil, endpoint.password == nil,
              endpoint.path.isEmpty || endpoint.path == "/", endpoint.query == nil, endpoint.fragment == nil,
              let ca = SecCertificateCreateWithData(nil, der as CFData) else {
            throw PluginTranscriptionError.notConfigured
        }
        if ProcessInfo.processInfo.environment["TERMFT_IMPORT_KEY"] == "1", let line = readLine() {
            guard Self.valid(line) else { throw PluginTranscriptionError.invalidApiKey }
            try host.storeSecret(key: "api-key", value: line)
        }
        guard let key = host.loadSecret(key: "api-key"), Self.valid(key) else {
            throw PluginTranscriptionError.invalidApiKey
        }
        self.endpoint = endpoint
        self.ca = ca
        self.key = key
    }

    private static func valid(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.allSatisfy { (33...126).contains($0) }
    }
}

private extension Configuration {
    func request(_ suffix: String) -> URLRequest {
        let url = endpoint.appending(path: suffix)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    func send(_ request: URLRequest) async throws -> PluginTranscriptionResult {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.urlCredentialStorage = nil
        settings.httpCookieStorage = nil
        settings.timeoutIntervalForResource = 90
        let session = URLSession(configuration: settings, delegate: Trust(self), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .cancelled {
                throw PluginTranscriptionError.networkError("TermFT TLS authentication failed.")
            }
            throw PluginTranscriptionError.networkError("TermFT: " + error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw PluginTranscriptionError.apiError("TermFT HTTP \(status)") }
        struct Result: Decodable { let text: String }
        return try PluginTranscriptionResult(text: JSONDecoder().decode(Result.self, from: data).text)
    }
}

private final class Trust: NSObject, URLSessionTaskDelegate {
    let config: Configuration
    init(_ config: Configuration) { self.config = config }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == config.endpoint.host, space.port == (config.endpoint.port ?? 443),
              let trust = space.serverTrust,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, space.host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [config.ca] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

private actor LiveSession: LiveTranscriptionSession {
    private let output: OutputStream
    private let response: Task<PluginTranscriptionResult, Error>
    private var tail = Data()
    private var sentSamples = 0
    private var closed = false
    private static let limit = 60 * 16_000

    init(config: Configuration, request: URLRequest) throws {
        var input: InputStream?
        var writer: OutputStream?
        // Bound the queue to the server's duration limit so a stalled connection cannot block the actor.
        Stream.getBoundStreams(withBufferSize: Self.limit * 2, inputStream: &input, outputStream: &writer)
        guard let input, let writer else { throw URLError(.cannotCreateFile) }
        output = writer
        output.open()
        var upload = request
        upload.httpBodyStream = input
        response = Task { [upload] in try await config.send(upload) }
    }

    func appendAudio(samples: [Float]) async throws {
        guard !closed else { throw CancellationError() }
        guard samples.count <= Self.limit - sentSamples else {
            await cancel()
            throw PluginTranscriptionError.fileTooLarge
        }
        sentSamples += samples.count
        tail.append(PluginWavEncoder.encode(samples).dropFirst(44))
        while tail.count >= 640 {
            try write(640)
        }
    }

    private func write(_ count: Int) throws {
        try tail.withUnsafeBytes { bytes in
            var offset = 0
            while offset < count {
                let written = output.write(bytes.bindMemory(to: UInt8.self).baseAddress! + offset, maxLength: count - offset)
                guard written > 0 else { throw output.streamError ?? URLError(.networkConnectionLost) }
                offset += written
            }
        }
        tail.removeFirst(count)
    }

    func finish() async throws -> PluginTranscriptionResult {
        guard !closed else { throw CancellationError() }
        closed = true
        do {
            try write(tail.count)
        } catch {
            await cancel()
            throw error
        }
        output.close()
        return try await withTaskCancellationHandler {
            try await response.value
        } onCancel: {
            response.cancel()
        }
    }

    func cancel() async {
        closed = true
        response.cancel()
        _ = await response.result
        output.close()
    }
}
