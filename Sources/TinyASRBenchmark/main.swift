import AVFoundation
import Darwin
import Foundation
import TinyASR

private let sampleRate = 16_000
private let beamWidth: UInt32 = 4

private struct BenchmarkError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct Distribution: Encodable {
    let min: Double
    let median: Double
    let p95: Double
    let max: Double

    init(_ values: [Double]) {
        precondition(!values.isEmpty)
        let sorted = values.sorted()
        min = sorted[0]
        let middle = sorted.count / 2
        median = sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
        p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        max = sorted[sorted.count - 1]
    }
}

private struct Run: Encodable {
    let elapsedSeconds: Double
    let realTimeFactor: Double
    let wordCount: Int
}

private struct StreamingRun: Encodable {
    let run: Run
    let pushLatencyMilliseconds: Distribution
    let finalizeMilliseconds: Double
    let firstCommitInputSeconds: Double?
    let pushCount: Int
}

private struct Report: Encodable {
    let nativeVersion: UInt32
    let operatingSystem: String
    let physicalMemoryBytes: UInt64
    let logicalProcessorCount: Int
    let language: String
    let threads: UInt32
    let beamWidth: UInt32
    let durationSeconds: Double
    let chunkMilliseconds: Int
    let warmupsPerMode: Int
    let modelLoadSeconds: [Double]
    let fileRuns: [Run]
    let streamingRuns: [StreamingRun]
    let modelLoadSummarySeconds: Distribution
    let fileSummarySeconds: Distribution
    let streamingSummarySeconds: Distribution
    let peakResidentBytes: Int64?
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private func seconds(since start: UInt64) -> Double {
    Double(now() - start) / 1_000_000_000
}

private func readPCM(url: URL, chunkFrames: Int) throws -> ([[Float]], Double) {
    let audio = try AVAudioFile(forReading: url)
    let format = audio.processingFormat
    guard format.sampleRate == Double(sampleRate),
          format.channelCount == 1,
          audio.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames))
    else {
        throw BenchmarkError(message: "Provide a nonempty 16 kHz mono audio file.")
    }

    var chunks: [[Float]] = []
    var count = 0
    while audio.framePosition < audio.length {
        try audio.read(into: buffer)
        guard buffer.frameLength > 0, let data = buffer.floatChannelData?[0] else {
            throw BenchmarkError(message: "Failed to decode PCM.")
        }
        let pcm = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        guard pcm.allSatisfy({ $0.isFinite && $0 >= -1 && $0 <= 1 }) else {
            throw BenchmarkError(message: "Audio samples must be finite and in [-1, 1].")
        }
        chunks.append(pcm)
        count += pcm.count
    }
    return (chunks, Double(count) / Double(sampleRate))
}

private func fileRun(model: Model, audio: URL, language: String, duration: Double) throws -> Run {
    let start = now()
    let words = try model.transcribe(fileURL: audio, language: language, beamWidth: beamWidth)
    let elapsed = seconds(since: start)
    guard !words.isEmpty else {
        throw BenchmarkError(message: "No file transcript: use an audible speech fixture and matching language.")
    }
    return Run(elapsedSeconds: elapsed, realTimeFactor: elapsed / duration, wordCount: words.count)
}

private func streamingRun(model: Model, chunks: [[Float]], language: String, duration: Double) throws -> StreamingRun {
    var words: [Word] = []
    var latencies: [Double] = []
    var fedFrames = 0
    var firstCommit: Double?
    func consume(_ events: [RecognitionEvent]) {
        for event in events {
            switch event.type {
            case "commit":
                let committed = event.words ?? []
                if firstCommit == nil && !committed.isEmpty {
                    firstCommit = Double(fedFrames) / Double(sampleRate)
                }
                words += committed
            case "replace":
                words = event.words ?? []
                if firstCommit == nil && !words.isEmpty {
                    firstCommit = Double(fedFrames) / Double(sampleRate)
                }
            default: break
            }
        }
    }

    let start = now()
    let session = try model.makeStreamingRecognizer(language: language, beamWidth: beamWidth, lowCPU: false)
    for pcm in chunks {
        fedFrames += pcm.count
        let pushStart = now()
        let events = try session.push(pcm)
        latencies.append(seconds(since: pushStart) * 1_000)
        consume(events)
    }
    let finalizeStart = now()
    let finalEvents = try session.finish()
    let finalize = seconds(since: finalizeStart) * 1_000
    consume(finalEvents)
    let elapsed = seconds(since: start)
    guard !words.isEmpty else {
        throw BenchmarkError(message: "No streaming transcript: use an audible speech fixture and matching language.")
    }
    return StreamingRun(
        run: Run(elapsedSeconds: elapsed, realTimeFactor: elapsed / duration, wordCount: words.count),
        pushLatencyMilliseconds: Distribution(latencies),
        finalizeMilliseconds: finalize,
        firstCommitInputSeconds: firstCommit,
        pushCount: latencies.count
    )
}

private func peakRSS() -> Int64? {
    var usage = rusage()
    // Darwin reports ru_maxrss in bytes (Linux uses KiB).
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
    return Int64(usage.ru_maxrss)
}

private func benchmark() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard (4...7).contains(args.count),
          let threads = UInt32(args.count >= 5 ? args[4] : "4"), (1...64).contains(threads),
          let repeats = Int(args.count >= 6 ? args[5] : "5"), (1...100).contains(repeats),
          let chunkMS = Int(args.count >= 7 ? args[6] : "200"), (10...1000).contains(chunkMS)
    else {
        throw BenchmarkError(message: "Usage: tinyasr-benchmark <model.tzf> <vad.onnx> <language> <16kHz-mono.wav> [threads=4] [repeats=5] [chunk-ms=200]")
    }
    let asrURL = URL(fileURLWithPath: args[0])
    let vadURL = URL(fileURLWithPath: args[1])
    let language = args[2]
    let audio = URL(fileURLWithPath: args[3])
    // Read and validate streaming PCM outside the timed recognizer calls.
    let (chunks, duration) = try readPCM(url: audio, chunkFrames: sampleRate * chunkMS / 1000)

    var loadTimes: [Double] = []
    var warmModel: Model?
    for index in 0..<repeats {
        let start = now()
        let model = try Model(asrURL: asrURL, vadURL: vadURL, threads: threads)
        loadTimes.append(seconds(since: start))
        if index == repeats - 1 { warmModel = model }
    }
    guard let model = warmModel else { throw BenchmarkError(message: "No model loaded.") }

    // One warm-up per recognition mode, excluded from measured runs.
    _ = try fileRun(model: model, audio: audio, language: language, duration: duration)
    _ = try streamingRun(model: model, chunks: chunks, language: language, duration: duration)

    // Alternate modes so that one does not systematically run after the other group.
    var files: [Run] = []
    var streams: [StreamingRun] = []
    for _ in 0..<repeats {
        files.append(try fileRun(model: model, audio: audio, language: language, duration: duration))
        streams.append(try streamingRun(model: model, chunks: chunks, language: language, duration: duration))
    }

    let info = ProcessInfo.processInfo
    let report = Report(
        nativeVersion: Model.nativeVersion,
        operatingSystem: info.operatingSystemVersionString,
        physicalMemoryBytes: info.physicalMemory,
        logicalProcessorCount: info.processorCount,
        language: language,
        threads: threads,
        beamWidth: beamWidth,
        durationSeconds: duration,
        chunkMilliseconds: chunkMS,
        warmupsPerMode: 1,
        modelLoadSeconds: loadTimes,
        fileRuns: files,
        streamingRuns: streams,
        modelLoadSummarySeconds: Distribution(loadTimes),
        fileSummarySeconds: Distribution(files.map(\.elapsedSeconds)),
        streamingSummarySeconds: Distribution(streams.map(\.run.elapsedSeconds)),
        peakResidentBytes: peakRSS()
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(report)
    print(String(decoding: data, as: UTF8.self))
}

do {
    try benchmark()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
