import Foundation
import TinyASR

let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 4 else {
    FileHandle.standardError.write(Data("Usage: tinyasr-transcribe <model.tzf> <vad.onnx> <language> <audio-file>\n".utf8))
    exit(64)
}
do {
    let model = try Model(asrURL: URL(fileURLWithPath: args[0]), vadURL: URL(fileURLWithPath: args[1]), threads: 4)
    let words = try model.transcribe(fileURL: URL(fileURLWithPath: args[3]), language: args[2])
    print(Word.render(words))
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
