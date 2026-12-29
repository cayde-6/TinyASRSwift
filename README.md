# TinyASRSwift

[![CI](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml/badge.svg)](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml)

Independent Swift wrapper for [Telegram's TinyASR](https://huggingface.co/TelegramMessenger/TinyASR): fully local speech recognition on iOS and macOS.

TinyASR is developed by [Dmitro Karaush](https://github.com/dkaraush/tinyasr). This Swift package provides RAII-managed native models and recognizers, typed word timestamps and streaming events, and incremental file conversion using AVFoundation. No server or API key is required. Model files are not bundled; download the language packs your app needs.

## Requirements

- iOS 15+ or macOS 12+, with Xcode 15+ (Swift 5.9).
- Native static XCFramework (device arm64, simulator arm64/x86_64, macOS arm64/x86_64).
- A decompressed TinyASR language pack and Silero VAD model.

## Swift Package Manager

Add `https://github.com/cayde-6/TinyASRSwift` as a package dependency and select the **TinyASR** library.

Download models from the upstream model repository:

```sh
./Scripts/download-models.sh en-ru-uk
```

For Serbian, run `./Scripts/download-models.sh bg-sr-hr-bs-sl-mk`. The script pins the Apache-2.0 model revision `0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239`. The Serbian codes are `sr` (Cyrillic) and `sr_latn` (Latin); inspect `model.languages` for other exact language/script codes.

## Transcribe an audio file

```swift
import Foundation
import TinyASR

let model = try Model(
    asrURL: URL(fileURLWithPath: "/path/to/en-ru-uk.tzf"),
    vadURL: URL(fileURLWithPath: "/path/to/silero_vad.onnx"),
    threads: 4
)

// Run blocking inference off the main actor.
let audioURL = URL(fileURLWithPath: "/path/to/recording.m4a")
let words = try model.transcribe(fileURL: audioURL, language: "ru")
print(Word.render(words))
for word in words {
    print(word.start, word.end, word.text)
}
```

File decoding uses AVAudioFile and AVAudioConverter to feed bounded mono 16 kHz PCM chunks. Memory required by returned words grows with the transcript. No audio is transmitted.

## Streaming

```swift
let session = try model.makeStreamingRecognizer(language: "en")
for chunk in pcmChunks {
    // Float32, mono, 16 kHz, samples in [-1, 1].
    for event in try session.push(chunk) {
        // commit: append event.words
        // replace: replace committed words (optional paragraph model)
        // partial: replace provisional open/tail text
        // eou: end-of-turn score (event.p) and timestamp (event.at)
        print(event.type, event.words ?? [], event.open ?? [])
    }
}
let finalEvents = try session.finish()
```

The caller owns microphone permissions and audio capture; the library is UI-independent. Models hold their native allocation while any associated recognizer exists, and recognizers serialize their native calls. Each recognizer accepts exactly one language per recognition. Do not reuse one recognizer after `finish()`.

## macOS CLI

```sh
swift run -c release tinyasr-transcribe Models/en-ru-uk.tzf Models/silero_vad.onnx en recording.wav
```

## Performance benchmark

Measure the Swift wrapper and bundled native TinyASR runtime in a Release build on macOS:

```sh
./Scripts/download-models.sh en-ru-uk
./Scripts/make-benchmark-fixture.sh
swift run -c release tinyasr-benchmark Models/en-ru-uk.tzf Models/silero_vad.onnx en .build/benchmark/english.wav 4 5 200
```

A local Apple M1 Pro run (35.1 s of synthetic English speech, four threads, five measured samples) produced a median file transcription time of **0.579 s (60.7× real-time)** and an offline-fed streaming time of **8.664 s (4.05×)**. These are illustrative host-specific measurements, not accuracy or physical-device results.

The benchmark reports initialization, file and streaming recognition latency, real-time factors, streaming chunk latency, and peak process resident memory as JSON. See [methodology, measurements and limitations](Benchmarks/README.md).

## Build from source

The XCFramework contains the pinned upstream runtime (no additional Rust dependencies). To rebuild on macOS, install Xcode and Rust via [rustup](https://rustup.rs), then:

```sh
./Scripts/build-xcframework.sh
swift test
```

Enable model-backed tests by setting `TINYASR_TEST_MODELS` to the absolute path of your unpacked models directory and optionally `TINYASR_TEST_AUDIO` to an English recording beginning with "Hello", and `TINYASR_TEST_PCM` to a 16 kHz mono WAV with that same opening. See [upstream model card](https://huggingface.co/TelegramMessenger/TinyASR) for the full accuracy benchmark.

## Validation

- Native API version 10; macOS arm64, iOS arm64 and iOS simulator builds are supported by the prebuilt slices.
- Nine tests passed on Apple Silicon macOS and an iOS simulator, including actual file transcription (English, Russian) and English streaming. A shared South Slavic phrase generated with a Croatian TTS voice was recognized in Serbian Latin and Cyrillic. Both generic iOS device and simulator builds passed; no physical iPhone inference or Intel execution has been tested. These are functional smoke tests, not independent accuracy benchmarks.
- The Rust library and headers are pinned to [upstream c2e03f2](https://github.com/dkaraush/tinyasr/commit/c2e03f26442ab2e4b9e14c3919a85eede2f86d84).

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The upstream runtime and models are currently Apache-2.0; always review licenses for any additional model or asset you distribute. Silero VAD is MIT. No affiliation with Telegram.
