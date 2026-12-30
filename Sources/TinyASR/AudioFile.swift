import AVFoundation
import Foundation

public enum AudioFileError: Error, LocalizedError {
    case unsupportedFormat
    case conversionFailed
    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "Cannot create the audio converter."
        case .conversionFailed: return "Audio conversion did not complete."
        }
    }
}

extension Model {
    /// Transcribe a local audio file supported by AVAudioFile. Resamples and downmixes
    /// incrementally, retaining only one converted buffer at a time. Call off the UI thread.
    public func transcribe(fileURL: URL, language: String, beamWidth: UInt32 = 4) throws -> [Word] {
        try transcribe(fileURL: fileURL, language: language, beamWidth: beamWidth, context: nil)
    }

    /// Transcribe a local file with an optional local decoder context.
    public func transcribe(fileURL: URL, language: String, beamWidth: UInt32 = 4, context: RecognitionContext?) throws -> [Word] {
        let recognizer = try makeFileRecognizer(language: language, beamWidth: beamWidth, context: context)
        let audioFile = try AVAudioFile(forReading: fileURL)
        let source = audioFile.processingFormat
        guard let destination = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: destination),
              let output = AVAudioPCMBuffer(pcmFormat: destination, frameCapacity: 4096) else {
            throw AudioFileError.unsupportedFormat
        }
        var result: [Word] = []
        var inputError: Error?
        var reachedEnd = false
        while !reachedEnd {
            output.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                guard inputError == nil, audioFile.framePosition < audioFile.length else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: max(1, min(requested, 8192))) else {
                    inputError = AudioFileError.unsupportedFormat
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try audioFile.read(into: input)
                    inputStatus.pointee = input.frameLength == 0 ? .endOfStream : .haveData
                    return input.frameLength == 0 ? nil : input
                } catch {
                    inputError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let inputError { throw inputError }
            if let conversionError { throw conversionError }
            if output.frameLength > 0, let channel = output.floatChannelData?[0] {
                let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
                    .map { $0.isFinite ? min(1, max(-1, $0)) : $0 }
                result += try recognizer.push(samples)
            }
            switch status {
            case .endOfStream: reachedEnd = true
            case .haveData:
                guard output.frameLength > 0 else { throw AudioFileError.conversionFailed }
            case .inputRanDry, .error: throw AudioFileError.conversionFailed
            @unknown default: throw AudioFileError.conversionFailed
            }
        }
        result += try recognizer.finish()
        return result
    }
}
