import AVFoundation
import XCTest
@testable import TinyASR

final class TinyASRTests: XCTestCase {
    func testNativeVersion() {
        XCTAssertEqual(Model.nativeVersion, 10)
    }

    func testBadPathsReturnError() {
        XCTAssertThrowsError(try Model(asrURL: URL(fileURLWithPath: "/nonexistent/model"), vadURL: URL(fileURLWithPath: "/nonexistent/vad")))
    }

    func testWordRendering() throws {
        let data = Data(#"[{"text":"Hello","start":0,"end":0.2},{"text":",","start":0.2,"end":0.2,"join":true},{"text":"world!","start":0.3,"end":0.6}]"#.utf8)
        XCTAssertEqual(Word.render(try JSONDecoder().decode([Word].self, from: data)), "Hello, world!")
    }

    private func model() throws -> Model {
        guard let path = ProcessInfo.processInfo.environment["TINYASR_TEST_MODELS"] else {
            throw XCTSkip("Set TINYASR_TEST_MODELS to an unpacked models directory")
        }
        let folder = URL(fileURLWithPath: path)
        return try Model(asrURL: folder.appendingPathComponent("en-ru-uk.tzf"), vadURL: folder.appendingPathComponent("silero_vad.onnx"), threads: 2)
    }

    func testModelValidationAndStreamingLifecycle() throws {
        let model = try model()
        XCTAssertTrue(model.languages.contains("en"))
        XCTAssertTrue(model.languages.contains("ru"))
        XCTAssertThrowsError(try model.makeStreamingRecognizer(language: "invalid"))
        let stream = try model.makeStreamingRecognizer(language: "en")
        XCTAssertThrowsError(try stream.push([.nan]))
        XCTAssertThrowsError(try stream.push([1.01]))
        _ = try stream.push(Array(repeating: 0, count: 16_000))
        _ = try stream.finish()
        XCTAssertThrowsError(try stream.finish())
        XCTAssertThrowsError(try stream.push([0]))
    }

    func testFileLifecycle() throws {
        let file = try model().makeFileRecognizer(language: "en")
        XCTAssertThrowsError(try file.push([.infinity]))
        XCTAssertTrue(try file.push(Array(repeating: 0, count: 16_000)).isEmpty)
        XCTAssertTrue(try file.finish().isEmpty)
        XCTAssertThrowsError(try file.push([0]))
    }

    func testAudioFileTranscription() throws {
        guard let audio = ProcessInfo.processInfo.environment["TINYASR_TEST_AUDIO"] else {
            throw XCTSkip("Set TINYASR_TEST_AUDIO to the English speech fixture")
        }
        let words = try model().transcribe(fileURL: URL(fileURLWithPath: audio), language: "en")
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(Word.render(words).lowercased().contains("hello"))
        XCTAssertTrue(words.allSatisfy { $0.start <= $0.end })
    }
    func testStreamingSpeech() throws {
        guard let audio = ProcessInfo.processInfo.environment["TINYASR_TEST_PCM"] else {
            throw XCTSkip("Set TINYASR_TEST_PCM to a 16 kHz mono WAV containing Hello")
        }
        let input = try AVAudioFile(forReading: URL(fileURLWithPath: audio))
        XCTAssertEqual(input.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(input.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 3200))
        let recognizer = try model().makeStreamingRecognizer(language: "en")
        var committed: [Word] = []
        func consume(_ events: [RecognitionEvent]) {
            for event in events {
                switch event.type {
                case "commit": committed.append(contentsOf: event.words ?? [])
                case "replace": committed = event.words ?? []
                default: break
                }
            }
        }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            consume(try recognizer.push(samples))
        }
        consume(try recognizer.finish())
        XCTAssertTrue(Word.render(committed).lowercased().contains("hello"))
    }
    func testRussianAudioFile() throws {
        guard let audio = ProcessInfo.processInfo.environment["TINYASR_TEST_RUSSIAN_AUDIO"] else {
            throw XCTSkip("Set TINYASR_TEST_RUSSIAN_AUDIO to Russian speech containing Привет")
        }
        let words = try model().transcribe(fileURL: URL(fileURLWithPath: audio), language: "ru")
        XCTAssertTrue(Word.render(words).lowercased().contains("привет"))
    }

    func testSerbianScripts() throws {
        guard let path = ProcessInfo.processInfo.environment["TINYASR_TEST_MODELS"],
              let audio = ProcessInfo.processInfo.environment["TINYASR_TEST_SERBIAN_AUDIO"] else {
            throw XCTSkip("Set TINYASR_TEST_MODELS and TINYASR_TEST_SERBIAN_AUDIO for a phrase containing Dobar dan")
        }
        let directory = URL(fileURLWithPath: path)
        let model = try Model(asrURL: directory.appendingPathComponent("bg-sr-hr-bs-sl-mk.tzf"), vadURL: directory.appendingPathComponent("silero_vad.onnx"))
        XCTAssertTrue(model.languages.contains("sr"))
        XCTAssertTrue(model.languages.contains("sr_latn"))
        let url = URL(fileURLWithPath: audio)
        let latin = try model.transcribe(fileURL: url, language: "sr_latn")
        let cyrillic = try model.transcribe(fileURL: url, language: "sr")
        XCTAssertTrue(Word.render(latin).lowercased().contains("dobar dan"))
        XCTAssertTrue(Word.render(cyrillic).lowercased().contains("добар дан"))
    }
}
