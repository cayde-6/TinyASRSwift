import Foundation
import TinyASR

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
Usage: tinyasr-transcribe <model.tzf> <vad.onnx> <language> <audio-file> [--hotwords <UTF-8 file (raw-text extraction)> | --phrases <UTF-8 file (explicit phrases)>] [--context-score <positive float>]

"""
func failUsage() -> Never {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(64)
}
guard args.count >= 4, (args.count - 4).isMultiple(of: 2) else { failUsage() }

do {
    var hotwords: [String]?
    var explicit = false
    var score: Float?
    var index = 4
    while index < args.count {
        switch args[index] {
        case "--hotwords", "--phrases":
            guard hotwords == nil else { failUsage() }
            explicit = args[index] == "--phrases"
            hotwords = try String(contentsOfFile: args[index + 1], encoding: .utf8)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case "--context-score":
            guard score == nil, let value = Float(args[index + 1]), value.isFinite, value > 0 else { failUsage() }
            score = value
        default:
            failUsage()
        }
        index += 2
    }
    guard score == nil || hotwords != nil else { failUsage() }
    let context = hotwords.map { explicit ? RecognitionContext(phrases: $0, score: score) : RecognitionContext(hotwords: $0, score: score) }
    let model = try Model(asrURL: URL(fileURLWithPath: args[0]), vadURL: URL(fileURLWithPath: args[1]), threads: 4)
    let words = try model.transcribe(fileURL: URL(fileURLWithPath: args[3]), language: args[2], context: context)
    print(Word.render(words))
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
