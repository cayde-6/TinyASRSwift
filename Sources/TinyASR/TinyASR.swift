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
        try StreamingRecognizer(model: self, language: language, beamWidth: beamWidth, lowCPU: lowCPU)
    }

    public func makeFileRecognizer(language: String, beamWidth: UInt32 = 4) throws -> FileRecognizer {
        try FileRecognizer(model: self, language: language, beamWidth: beamWidth)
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
