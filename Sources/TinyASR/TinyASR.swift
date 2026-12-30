import CTinyASR
import Foundation

public enum TinyASRError: Error, LocalizedError, Equatable {
    case native(String)
    case invalidPCM
    case finished
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .native(let message): return message
        case .invalidPCM: return "Expected finite mono 16 kHz PCM samples in [-1, 1]."
        case .finished: return "The recognition has already finished."
        case .invalidResponse: return "Invalid native recognition response."
        }
    }
}

public struct Word: Codable, Equatable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double
    public let join: Bool?

    public static func render(_ words: [Word]) -> String {
        var text = ""
        for word in words {
            if !text.isEmpty && word.join != true { text += " " }
            text += word.text
        }
        return text
    }
}

/// A streaming event; committed words are final unless a later replace event arrives.
public struct RecognitionEvent: Decodable, Sendable {
    public let type: String
    public let words: [Word]?
    public let open: [Word]?
    public let tail: [Word]?
    public let at: Double?
    public let p: Double?
}

public enum RecognitionContextError: Error, LocalizedError, Equatable {
    case invalidText
    case invalidScore
    case tooManyPhrases
    case nativeRejectedPhrases

    public var errorDescription: String? {
        switch self {
        case .invalidText: return "Context text cannot contain NUL characters."
        case .invalidScore: return "An explicit context score must be finite and positive."
        case .tooManyPhrases: return "At most 64 explicit phrases are accepted."
        case .nativeRejectedPhrases: return "The native engine rejected the explicit phrase list."
        }
    }
}

/// Local decoder biasing from prioritized text. The native engine extracts a limited
/// set of rare words and adjacent title phrases from these sources for the selected language.
/// This is a hint to recognition, not a guaranteed vocabulary or exact replacement rule.
public struct RecognitionContext: Equatable, Sendable {
    /// Highest-priority text, such as a person/project name or short list of expected terms.
    public let title: String?
    /// Lower-priority descriptive text.
    public let description: String?
    /// Intermediate-priority media caption or other contextual text.
    public let caption: String?
    /// Optional per-token bias bonus. Nil uses the native engine's default.
    /// Explicit values must be finite and positive. Larger values can introduce false matches.
    public let score: Float?
    /// If non-nil, use the native explicit phrase list rather than extracting candidates from raw text.
    public let phrases: [String]?

    public init(title: String? = nil, description: String? = nil, caption: String? = nil, score: Float? = nil) {
        self.title = title
        self.description = description
        self.caption = caption
        self.score = score
        self.phrases = nil
    }

    /// Presents phrases as highest-priority raw text. Separators break adjacency
    /// between phrases; the engine still performs its native candidate extraction.
    public init(hotwords: [String], score: Float? = nil) {
        self.init(title: hotwords.joined(separator: " | "), score: score)
    }

    /// Bias the decoder toward up to 64 explicitly supplied phrases. An empty list clears
    /// the hint. The model may ignore empty, unencodable or otherwise unusable phrases;
    /// this is not a guarantee of recognition or exact replacement. Nil score uses 1.3.
    public init(phrases: [String], score: Float? = nil) {
        self.title = nil
        self.description = nil
        self.caption = nil
        self.score = score
        self.phrases = phrases
    }

    func validate() throws {
        if let score, !score.isFinite || score <= 0 {
            throw RecognitionContextError.invalidScore
        }
        if let phrases, phrases.count > 64 { throw RecognitionContextError.tooManyPhrases }
        guard (phrases ?? [title, description, caption].compactMap({ $0 })).allSatisfy({
            !$0.utf8.contains(0)
        }) else {
            throw RecognitionContextError.invalidText
        }
    }
}

private func withOptionalCString<T>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
    if let value { return value.withCString { body($0) } }
    return body(nil)
}

// The native functions build and own their context graph synchronously; these pointers
// are valid only for the duration of the call. Nil context clears the previous graph.
private func withNativeContext(_ context: RecognitionContext?, _ body: (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Float) -> Void) throws {
    try context?.validate()
    withOptionalCString(context?.title) { title in
        withOptionalCString(context?.description) { description in
            withOptionalCString(context?.caption) { caption in
                body(title, description, caption, context?.score ?? 0)
            }
        }
    }
}

// Each nested withCString keeps the preceding strings alive through the final native call.
private func withPhrasePointers<T>(_ phrases: ArraySlice<String>, _ pointers: [UnsafePointer<CChar>?], _ body: ([UnsafePointer<CChar>?]) throws -> T) rethrows -> T {
    guard let phrase = phrases.first else { return try body(pointers) }
    return try phrase.withCString { pointer in
        try withPhrasePointers(phrases.dropFirst(), pointers + [pointer], body)
    }
}

private func withNativePhrases(_ phrases: [String], context: RecognitionContext, _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int, Float) -> Int32) throws {
    try context.validate()
    try withPhrasePointers(phrases[...], []) { pointers in
        let accepted = pointers.withUnsafeBufferPointer { body($0.baseAddress, $0.count, context.score ?? 0) }
        guard accepted == 1 else { throw RecognitionContextError.nativeRejectedPhrases }
    }
}

/// Owns a native model and keeps it alive for its recognizers.
/// The native model permits concurrent sessions; setup is immutable after initialization.
public final class Model: @unchecked Sendable {
    fileprivate let handle: OpaquePointer

    public static var nativeVersion: UInt32 { tinyasr_version() }

    /// Model files must be decompressed (not .gz). All processing is local.
    public init(asrURL: URL, vadURL: URL, paragraphURL: URL? = nil, threads: UInt32 = 1) throws {
        var error = [CChar](repeating: 0, count: 1024)
        guard let pointer = tinyasr_load_file(asrURL.path, vadURL.path, &error, error.count) else {
            throw TinyASRError.native(String(cString: error))
        }
        if let paragraphURL {
            guard tinyasr_set_para_file(pointer, paragraphURL.path, &error, error.count) == 1 else {
                tinyasr_free(pointer)
                throw TinyASRError.native(String(cString: error))
            }
        }
        tinyasr_set_threads(pointer, max(1, threads))
        handle = pointer
    }

    deinit { tinyasr_free(handle) }

    public var languages: [String] {
        (0..<tinyasr_lang_count(handle)).compactMap {
            tinyasr_lang(handle, $0).map { String(cString: $0) }
        }
    }

    public func makeStreamingRecognizer(language: String, beamWidth: UInt32 = 4, lowCPU: Bool = false) throws -> StreamingRecognizer {
        try makeStreamingRecognizer(language: language, beamWidth: beamWidth, lowCPU: lowCPU, context: nil)
    }

    /// Creates a streaming recognizer and installs the context before any audio is pushed.
    public func makeStreamingRecognizer(language: String, beamWidth: UInt32 = 4, lowCPU: Bool = false, context: RecognitionContext?) throws -> StreamingRecognizer {
        let recognizer = try StreamingRecognizer(model: self, language: language, beamWidth: beamWidth, lowCPU: lowCPU)
        try recognizer.setContext(context)
        return recognizer
    }

    public func makeFileRecognizer(language: String, beamWidth: UInt32 = 4) throws -> FileRecognizer {
        try makeFileRecognizer(language: language, beamWidth: beamWidth, context: nil)
    }

    /// Creates a file recognizer and installs the context before any audio is pushed.
    public func makeFileRecognizer(language: String, beamWidth: UInt32 = 4, context: RecognitionContext?) throws -> FileRecognizer {
        let recognizer = try FileRecognizer(model: self, language: language, beamWidth: beamWidth)
        try recognizer.setContext(context)
        return recognizer
    }
}

// C JSON points into native scratch storage: decode synchronously before the next native call.
private func decode<T: Decodable>(_ pointer: UnsafePointer<CChar>?) throws -> T {
    guard let pointer else { throw TinyASRError.invalidResponse }
    return try JSONDecoder().decode(T.self, from: Data(String(cString: pointer).utf8))
}

private func validate(_ pcm: [Float]) throws {
    guard pcm.allSatisfy({ $0.isFinite && $0 >= -1 && $0 <= 1 }) else {
        throw TinyASRError.invalidPCM
    }
}

/// Retains the model; serializes calls, so multiple callers cannot race native scratch buffers.
public final class StreamingRecognizer: @unchecked Sendable {
    private let model: Model
    private let handle: OpaquePointer
    private let lock = NSLock()
    private var finished = false

    fileprivate init(model: Model, language: String, beamWidth: UInt32, lowCPU: Bool) throws {
        var error = [CChar](repeating: 0, count: 1024)
        guard let pointer = tinyasr_session_new(model.handle, language, nil, beamWidth, lowCPU ? 1 : 0, &error, error.count) else {
            throw TinyASRError.native(String(cString: error))
        }
        self.model = model
        handle = pointer
    }

    deinit { tinyasr_session_free(handle) }

    /// Replace the current recognition hint, or pass nil to clear it. Prefer setting
    /// the context before the first push. Changes affect subsequent decoder work,
    /// including later full-context re-decodes, not an automatic replay of prior audio.
    /// The selected language is unchanged.
    public func setContext(_ context: RecognitionContext?) throws {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        if let context, let phrases = context.phrases {
            try withNativePhrases(phrases, context: context) {
                tinyasr_session_set_context_phrases(handle, $0, $1, $2)
            }
        } else {
            try withNativeContext(context) {
                tinyasr_session_set_context(handle, $0, $1, $2, $3)
            }
        }
    }

    /// Replace the hint with an explicit phrase list; an empty array clears it.
    public func setContextPhrases(_ phrases: [String], score: Float? = nil) throws {
        try setContext(RecognitionContext(phrases: phrases, score: score))
    }

    public func push(_ pcm: [Float]) throws -> [RecognitionEvent] {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        try validate(pcm)
        guard !pcm.isEmpty else { return [] }
        return try pcm.withUnsafeBufferPointer {
            try decode(tinyasr_session_push(handle, $0.baseAddress, $0.count))
        }
    }

    public func finish() throws -> [RecognitionEvent] {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        finished = true
        return try decode(tinyasr_session_finish(handle))
    }
}

/// Feed recorded audio in bounded chunks; drain ready words after each push and after finishing.
public final class FileRecognizer: @unchecked Sendable {
    private let model: Model
    private let handle: OpaquePointer
    private let lock = NSLock()
    private var finished = false

    fileprivate init(model: Model, language: String, beamWidth: UInt32) throws {
        var error = [CChar](repeating: 0, count: 1024)
        guard let pointer = tinyasr_file_new(model.handle, language, beamWidth, &error, error.count) else {
            throw TinyASRError.native(String(cString: error))
        }
        self.model = model
        handle = pointer
    }

    deinit { tinyasr_file_free(handle) }

    /// Replace the current recognition hint, or pass nil to clear it. Prefer setting
    /// the context before the first push. Changes affect subsequent decoder work;
    /// words already returned are not re-transcribed. The selected language is unchanged.
    public func setContext(_ context: RecognitionContext?) throws {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        if let context, let phrases = context.phrases {
            try withNativePhrases(phrases, context: context) {
                tinyasr_file_set_context_phrases(handle, $0, $1, $2)
            }
        } else {
            try withNativeContext(context) {
                tinyasr_file_set_context(handle, $0, $1, $2, $3)
            }
        }
    }

    /// Replace the hint with an explicit phrase list; an empty array clears it.
    public func setContextPhrases(_ phrases: [String], score: Float? = nil) throws {
        try setContext(RecognitionContext(phrases: phrases, score: score))
    }

    public func push(_ pcm: [Float]) throws -> [Word] {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        try validate(pcm)
        if !pcm.isEmpty {
            pcm.withUnsafeBufferPointer { tinyasr_file_push(handle, $0.baseAddress, $0.count) }
        }
        return try drain()
    }

    public func finish() throws -> [Word] {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw TinyASRError.finished }
        finished = true
        tinyasr_file_finish(handle)
        return try drain()
    }

    private func drain() throws -> [Word] {
        var words: [Word] = []
        while let pointer = tinyasr_file_next(handle) {
            let chunk: [Word] = try decode(pointer)
            words.append(contentsOf: chunk)
        }
        return words
    }
}
