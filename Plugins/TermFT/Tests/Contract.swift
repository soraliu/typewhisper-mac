import Foundation
import TypeWhisperPluginSDK

struct Failure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

@main
struct Contract {
    static func main() async {
        do { try await run() }
        catch {
            print("FAIL: \(error)")
            exit(1)
        }
    }

    static func waitFor(_ marker: String) async throws {
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: ".build/" + marker) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("Server did not signal " + marker)
    }

    static func run() async throws {
        let manifest = try JSONDecoder().decode(
            PluginManifest.self, from: Data(contentsOf: URL(filePath: "manifest.json"))
        )
        guard manifest.id == "com.soraliu.termft",
              manifest.capabilities?.contains("live-dictation") == true,
              manifest.locality == "configurable" else { throw Failure("Manifest mismatch") }
        print("PASS: live dictation manifest")
        let host = try PluginTestHostServices(secrets: ["api-key": "fixture"])
        let plugin = TermFTPlugin()
        plugin.activate(host: host)
        guard !plugin.isConfigured else { throw Failure("Missing configuration accepted") }
        let endpoint = host.pluginDataDirectory.appending(path: "endpoint.txt")
        try Data(contentsOf: URL(filePath: ".build/ca.der")).write(to: host.pluginDataDirectory.appending(path: "ca.der"))
        try "http://localhost".write(to: endpoint, atomically: true, encoding: .utf8)
        plugin.activate(host: host)
        guard !plugin.isConfigured else { throw Failure("Plain HTTP accepted") }
        try "https://127.0.0.1:\(CommandLine.arguments[1])".write(to: endpoint, atomically: true, encoding: .utf8)
        plugin.activate(host: host)
        guard plugin.isConfigured else { throw Failure("Valid settings rejected") }
        print("PASS: local configuration")

        let session = try await plugin.createLiveTranscriptionSession(
            language: nil, translate: false, prompt: String(repeating: "词", count: 341) + ", 过长"
        ) { _ in true }
        try await session.appendAudio(samples: [1])
        try await session.appendAudio(samples: Array(repeating: 1, count: 319) + [-1])
        try await waitFor("first")
        let result = try await session.finish()
        guard result.text == "定稿" else { throw Failure("Incorrect final text") }
        print("PASS: live frames, prompt, tail and final JSON")

        let samples = [Float](repeating: 0, count: 320)
        let audio = AudioData(samples: samples, wavData: PluginWavEncoder.encode(samples), duration: 0.02)
        let file = try await plugin.transcribe(audio: audio, language: "en", translate: false, prompt: "fixture")
        guard file.text == result.text else { throw Failure("File result mismatch") }
        print("PASS: multipart WAV")

        let pending = try await plugin.createLiveTranscriptionSession(
            language: nil, translate: false, prompt: "cancel"
        ) { _ in true }
        try await pending.appendAudio(samples: samples)
        try await waitFor("started")
        await pending.cancel()
        try await waitFor("disconnected")
        do {
            _ = try await pending.finish()
            throw Failure("Cancelled session returned text")
        } catch is CancellationError {}
        print("PASS: cancel disconnects without committing audio")

        let finishing = try await plugin.createLiveTranscriptionSession(
            language: nil, translate: false, prompt: "finish"
        ) { _ in true }
        let task = Task { try await finishing.finish() }
        try await waitFor("finishing")
        task.cancel()
        try await waitFor("aborted")
        guard case .failure = await task.result else { throw Failure("Cancelled finish returned text") }
        print("PASS: cancelling finish disconnects the task")

        let redirect = try await plugin.createLiveTranscriptionSession(
            language: nil, translate: false, prompt: "redirect"
        ) { _ in true }
        do {
            _ = try await redirect.finish()
            throw Failure("Unexpected redirect success")
        } catch PluginTranscriptionError.apiError("TermFT HTTP 307") {}
        print("PASS: redirects rejected")

        try "https://localhost:\(CommandLine.arguments[1])".write(to: endpoint, atomically: true, encoding: .utf8)
        plugin.activate(host: host)
        do {
            _ = try await plugin.transcribe(audio: audio, language: "en", translate: false, prompt: "fixture")
            throw Failure("Wrong certificate host accepted")
        } catch PluginTranscriptionError.networkError(let reason) where reason.contains("TLS") {}
        print("PASS: wrong TLS identity fails explicitly")
    }
}
