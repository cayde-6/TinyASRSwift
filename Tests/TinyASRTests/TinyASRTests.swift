import AVFoundation
import CTinyASR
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

    func testRecognitionContextValuesAndValidation() throws {
        let context = RecognitionContext(title: "SwiftUI", description: "Проект", caption: "Fókus", score: 2)
        XCTAssertEqual(context.title, "SwiftUI")
        XCTAssertEqual(context.description, "Проект")
        XCTAssertEqual(context.caption, "Fókus")
        XCTAssertEqual(context.score, 2)
        try context.validate()
        let hotwords = RecognitionContext(hotwords: ["GitHub Actions", "Gradle", "Android SDK"])
        XCTAssertEqual(hotwords.title, "GitHub Actions | Gradle | Android SDK")
        XCTAssertNil(hotwords.score)
        try hotwords.validate()
        try RecognitionContext().validate()
        try RecognitionContext(hotwords: []).validate()
        for score: Float in [0, -1, .nan, .infinity, -.infinity] {
            XCTAssertThrowsError(try RecognitionContext(score: score).validate()) {
                XCTAssertEqual($0 as? RecognitionContextError, .invalidScore)
            }
        }
        for invalid in [
            RecognitionContext(title: "a\0b"),
            RecognitionContext(description: "a\0b"),
            RecognitionContext(caption: "a\0b"),
            RecognitionContext(hotwords: ["a\0b"])
        ] {
            XCTAssertThrowsError(try invalid.validate()) {
                XCTAssertEqual($0 as? RecognitionContextError, .invalidText)
            }
        }
    }

    func testExplicitPhraseValidation() throws {
        let context = RecognitionContext(phrases: ["GitHub Actions", "Gradle", "Ковалёв"])
        XCTAssertEqual(context.phrases, ["GitHub Actions", "Gradle", "Ковалёв"])
        XCTAssertNil(context.title)
        try context.validate()
        try RecognitionContext(phrases: []).validate()
        try RecognitionContext(phrases: Array(repeating: "Gradle", count: 64)).validate()
        XCTAssertThrowsError(try RecognitionContext(phrases: Array(repeating: "Gradle", count: 65)).validate()) {
            XCTAssertEqual($0 as? RecognitionContextError, .tooManyPhrases)
        }
        XCTAssertThrowsError(try RecognitionContext(phrases: ["a\0b"]).validate()) {
            XCTAssertEqual($0 as? RecognitionContextError, .invalidText)
        }
        XCTAssertThrowsError(try RecognitionContext(phrases: ["Gradle"], score: .nan).validate()) {
            XCTAssertEqual($0 as? RecognitionContextError, .invalidScore)
        }
    }

    func testNativeExplicitPhraseABIValidation() throws {
        guard let path = ProcessInfo.processInfo.environment["TINYASR_TEST_MODELS"] else {
            throw XCTSkip("Set TINYASR_TEST_MODELS")
        }
        let directory = URL(fileURLWithPath: path)
        var error = [CChar](repeating: 0, count: 1024)
        let m = try XCTUnwrap(tinyasr_load_file(directory.appendingPathComponent("en-ru-uk.tzf").path,
                                                directory.appendingPathComponent("silero_vad.onnx").path, &error, error.count))
        defer { tinyasr_free(m) }
        let f = try XCTUnwrap(tinyasr_file_new(m, "ru", 4, &error, error.count))
        defer { tinyasr_file_free(f) }
        let session = try XCTUnwrap(tinyasr_session_new(m, "ru", nil, 4, 0, &error, error.count))
        defer { tinyasr_session_free(session) }
        func check(_ pointer: UnsafePointer<UnsafePointer<CChar>?>?, _ count: Int, _ score: Float, _ status: Int32) {
            XCTAssertEqual(tinyasr_file_set_context_phrases(f, pointer, count, score), status)
            XCTAssertEqual(tinyasr_session_set_context_phrases(session, pointer, count, score), status)
        }
        XCTAssertEqual(tinyasr_file_set_context_phrases(nil, nil, 0, 0), 0)
        XCTAssertEqual(tinyasr_session_set_context_phrases(nil, nil, 0, 0), 0)
        check(nil, 0, 0, 1)
        check(nil, 1, 0, 0)
        check(nil, 65, 0, 0)
        check(nil, 0, .nan, 0)
        let missing: [UnsafePointer<CChar>?] = [nil]
        missing.withUnsafeBufferPointer { check($0.baseAddress, $0.count, 0, 0) }
        let malformed: [CChar] = [-1, 0]
        malformed.withUnsafeBufferPointer { bytes in
            let pointers = [bytes.baseAddress]
            pointers.withUnsafeBufferPointer { check($0.baseAddress, $0.count, 0, 0) }
        }
        "Gradle".withCString { phrase in
            let pointers = Array<UnsafePointer<CChar>?>(repeating: phrase, count: 64)
            pointers.withUnsafeBufferPointer { check($0.baseAddress, 64, 0, 1) }
            // The length check must precede reading the array.
            pointers.withUnsafeBufferPointer { check($0.baseAddress, 65, 0, 0) }
        }
        check(nil, 0, -1, 1)
    }

    func testExplicitPhraseFileAndStreaming() throws {
        let url = try contextFixture()
        let chunks = try contextFixturePCM(url)
        let model = try model()
        let phrases = ["GitHub Actions", "Gradle", "Android SDK"]
        let context = RecognitionContext(phrases: phrases)
        func file(_ recognizer: FileRecognizer) throws -> String {
            var words: [Word] = []
            for chunk in chunks { words += try recognizer.push(chunk) }
            words += try recognizer.finish()
            return Word.render(words)
        }
        func stream(_ recognizer: StreamingRecognizer) throws -> String {
            var committed: [Word] = []
            func consume(_ events: [RecognitionEvent]) {
                for event in events {
                    switch event.type {
                    case "commit": committed += event.words ?? []
                    case "replace": committed = event.words ?? []
                    default: break
                    }
                }
            }
            for chunk in chunks { consume(try recognizer.push(chunk)) }
            consume(try recognizer.finish())
            return Word.render(committed)
        }
        let baseline = try file(model.makeFileRecognizer(language: "ru"))
        let biased = try model.makeFileRecognizer(language: "ru", context: context)
        XCTAssertThrowsError(try biased.setContextPhrases(Array(repeating: "Gradle", count: 65)))
        let result = try file(biased)
        XCTAssertTrue(result.lowercased().contains("github actions"), result)
        XCTAssertTrue(result.lowercased().contains("gradle"), result)
        XCTAssertThrowsError(try biased.setContextPhrases([]))
        let clear = try model.makeFileRecognizer(language: "ru", context: context)
        try clear.setContextPhrases([])
        XCTAssertEqual(try file(clear), baseline)
        let streamBaseline = try stream(model.makeStreamingRecognizer(language: "ru"))
        let streamBiased = try model.makeStreamingRecognizer(language: "ru")
        try streamBiased.setContextPhrases(phrases)
        let streamResult = try stream(streamBiased)
        XCTAssertTrue(streamResult.lowercased().contains("github actions"), streamResult)
        XCTAssertTrue(streamResult.lowercased().contains("gradle"), streamResult)
        let streamClear = try model.makeStreamingRecognizer(language: "ru", context: context)
        try streamClear.setContext(nil)
        XCTAssertEqual(try stream(streamClear), streamBaseline)
    }

    func testContextLifecycleWithModel() throws {
        let model = try model()
        let context = RecognitionContext(title: "Фёдор Достоевский", description: "Android SDK", caption: "GitHub Actions")
        let invalid = RecognitionContext(score: .infinity)
        XCTAssertThrowsError(try model.makeStreamingRecognizer(language: "ru", context: invalid))
        XCTAssertThrowsError(try model.makeFileRecognizer(language: "ru", context: invalid))
        let stream = try model.makeStreamingRecognizer(language: "ru", context: context)
        try stream.setContext(context)
        XCTAssertThrowsError(try stream.setContext(invalid))
        try stream.setContext(nil)
        _ = try stream.push([0])
        try stream.setContext(RecognitionContext(hotwords: ["Ковалёв", "SwiftUI"]))
        _ = try stream.finish()
        XCTAssertThrowsError(try stream.setContext(nil)) {
            XCTAssertEqual($0 as? TinyASRError, .finished)
        }

        let file = try model.makeFileRecognizer(language: "ru", context: context)
        try file.setContext(context)
        XCTAssertThrowsError(try file.setContext(invalid))
        try file.setContext(nil)
        _ = try file.push([0])
        try file.setContext(RecognitionContext())
        _ = try file.finish()
        XCTAssertThrowsError(try file.setContext(nil)) {
            XCTAssertEqual($0 as? TinyASRError, .finished)
        }
    }

    private func contextFixture() throws -> URL {
        guard let audio = ProcessInfo.processInfo.environment["TINYASR_TEST_CONTEXT_AUDIO"] else {
            throw XCTSkip("Set TINYASR_TEST_CONTEXT_AUDIO to the documented 16 kHz mixed Russian/English fixture")
        }
        return URL(fileURLWithPath: audio)
    }

    private func contextFixturePCM(_ url: URL) throws -> [[Float]] {
        let input = try AVAudioFile(forReading: url)
        XCTAssertEqual(input.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(input.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 3200))
        var chunks: [[Float]] = []
        while input.framePosition < input.length {
            try input.read(into: buffer)
            let channel = try XCTUnwrap(buffer.floatChannelData?[0])
            chunks.append(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))))
        }
        return chunks
    }

    func testFileContextSpeechAndClear() throws {
        let url = try contextFixture()
        let model = try model()
        let context = RecognitionContext(hotwords: ["GitHub Actions", "Gradle", "Android SDK"])
        let baseline = Word.render(try model.transcribe(fileURL: url, language: "ru"))
        let biased = Word.render(try model.transcribe(fileURL: url, language: "ru", context: context))
        XCTAssertTrue(biased.lowercased().contains("github actions"), biased)
        XCTAssertTrue(biased.lowercased().contains("gradle"), biased)
        XCTAssertTrue(biased.lowercased().contains("android sdk"), biased)
        let chunks = try contextFixturePCM(url)
        func decode(_ recognizer: FileRecognizer) throws -> String {
            var words: [Word] = []
            for chunk in chunks { words += try recognizer.push(chunk) }
            words += try recognizer.finish()
            return Word.render(words)
        }
        let clear = try model.makeFileRecognizer(language: "ru", context: context)
        try clear.setContext(nil)
        XCTAssertEqual(try decode(clear), try decode(model.makeFileRecognizer(language: "ru")))
        let update = try model.makeFileRecognizer(language: "ru")
        try update.setContext(context)
        XCTAssertTrue(try decode(update).lowercased().contains("gradle"))
        XCTAssertFalse(baseline.isEmpty)
    }

    func testStreamingContextSpeechAndClear() throws {
        let chunks = try contextFixturePCM(contextFixture())
        let model = try model()
        let context = RecognitionContext(hotwords: ["GitHub Actions", "Gradle", "Android SDK"])
        func decode(_ recognizer: StreamingRecognizer) throws -> String {
            var committed: [Word] = []
            func consume(_ events: [RecognitionEvent]) {
                for event in events {
                    switch event.type {
                    case "commit": committed += event.words ?? []
                    case "replace": committed = event.words ?? []
                    default: break
                    }
                }
            }
            for chunk in chunks { consume(try recognizer.push(chunk)) }
            consume(try recognizer.finish())
            return Word.render(committed)
        }
        let baseline = try decode(model.makeStreamingRecognizer(language: "ru"))
        let biased = try decode(model.makeStreamingRecognizer(language: "ru", context: context))
        let clear = try model.makeStreamingRecognizer(language: "ru", context: context)
        try clear.setContext(nil)
        XCTAssertEqual(try decode(clear), baseline)
        XCTAssertFalse(biased.isEmpty)
        XCTAssertTrue(biased.lowercased().contains("github actions"), biased)
        XCTAssertTrue(biased.lowercased().contains("gradle"), biased)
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
