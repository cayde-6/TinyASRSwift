# TinyASRSwift

[![CI](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml/badge.svg)](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml)

Independent Swift wrapper for [Telegram's TinyASR](https://huggingface.co/TelegramMessenger/TinyASR): fully local speech recognition on iOS and macOS.

TinyASR is developed by [Dmitro Karaush](https://github.com/dkaraush/tinyasr). This Swift package provides RAII-managed native models and recognizers, typed word timestamps and streaming events, and incremental file conversion using AVFoundation. No server or API key is required. Model files are not bundled; download the language packs your app needs.

## Requirements

- iOS 15+ or macOS 12+, with Xcode 15+ (Swift 5.9).
- Native static XCFramework (device arm64, simulator arm64/x86_64, macOS arm64/x86_64).
- A decompressed TinyASR language pack and Silero VAD model.

## Quick Start

### 1. Install the Swift package

In Xcode, choose **File → Add Package Dependencies…**, enter
`https://github.com/cayde-6/TinyASRSwift.git`, select version **0.1.0**
(or a compatible version), and add the **TinyASR** library product to your
app target.

For a project managed by Swift Package Manager, add the package and product to
your existing `Package.swift`:

```swift
// Inside Package(...), in dependencies:
.package(url: "https://github.com/cayde-6/TinyASRSwift.git", from: "0.1.0")

// Inside your application/executable target's dependencies:
.product(name: "TinyASR", package: "TinyASRSwift")
```

The library is distributed with its native runtime. It does **not** bundle or
automatically download the model weights. Adding the package in Xcode does not
put this repository's helper scripts into your app project.

### 2. Download the model files

Open Terminal on your Mac. Make a separate checkout of the published release
outside your app's repository so you can use its exact download helper:

```sh
git clone --branch v0.1.0 --depth 1 https://github.com/cayde-6/TinyASRSwift.git TinyASRSwift-quickstart
cd TinyASRSwift-quickstart
git rev-parse HEAD
# Expected: f85bf5ba860e70cf0ba51b54688661e005a03873

./Scripts/download-models.sh en-ru-uk
ls -lh Models/en-ru-uk.tzf Models/silero_vad.onnx
```

The [tagged helper](https://github.com/cayde-6/TinyASRSwift/blob/v0.1.0/Scripts/download-models.sh)
downloads two gzip-compressed files from the
[pinned TinyASR model revision](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models)
and decompresses them into the checkout:

- `Models/en-ru-uk.tzf` — recognition weights for English, Russian and Ukrainian.
- `Models/silero_vad.onnx` — voice activity detection weights, required by the recognizer.

You can verify the downloaded, **decompressed** files against the SHA-256
values of this exact pinned revision:

```sh
shasum -a 256 Models/en-ru-uk.tzf Models/silero_vad.onnx
# 78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69  Models/en-ru-uk.tzf
# f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  Models/silero_vad.onnx
```

To download a different language pack, change the helper argument (for example,
`./Scripts/download-models.sh bg-sr-hr-bs-sl-mk` for the South Slavic pack).
Pass the explicit language code to each recognition session: `en`, `ru`,
`uk`, `sr` (Cyrillic) or `sr_latn` (Latin), as appropriate. Inspect
`model.languages` for the exact codes supported by your chosen pack.
Automatic language identification is not included.

### 3. Smoke-test offline recognition on macOS

From the same tagged checkout, generate a short recording using macOS text to
speech and transcribe it:

```sh
say -v Samantha -o hello-en.aiff "Hello world. This is a local speech recognition test."
swift run -c release tinyasr-transcribe Models/en-ru-uk.tzf Models/silero_vad.onnx en hello-en.aiff

say -v Milena -o hello-ru.aiff "Привет, мир. Это проверка распознавания речи."
swift run -c release tinyasr-transcribe Models/en-ru-uk.tzf Models/silero_vad.onnx ru hello-ru.aiff
```

Expect English and Russian transcripts, respectively (punctuation or individual
words can differ). If a voice is unavailable, list installed voices with
`say -v '?'`, install the relevant macOS system voice, or replace the input
with your own local speech recording in the selected language. No network
call is made during recognition once the model files and runtime are present.

### 4. Bundle the models in an Xcode app and transcribe a recording

Drag both decompressed model files into your Xcode **app project** (not the
Swift package), copy them into the project when prompted, and select your app
target's membership. Use regular file references/group membership rather
than a folder reference so both files are copied to the top level of the app's
resource directory. Check **Build Phases → Copy Bundle Resources** for both
files. This is independent of package resolution.

This function resolves those exact bundle resources and performs the
synchronous model load and transcription on a dedicated background queue:

```swift
import Foundation
import TinyASR

enum TinyASRAppError: Error {
    case missingModelFiles
}

private let tinyASRQueue = DispatchQueue(
    label: "com.example.tinyasr.inference",
    qos: .userInitiated
)

func transcribeBundledModels(
    audioURL: URL,
    language: String = "en"
) async throws -> [Word] {
    guard let asrURL = Bundle.main.url(forResource: "en-ru-uk", withExtension: "tzf"),
          let vadURL = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx")
    else {
        throw TinyASRAppError.missingModelFiles
    }

    return try await withCheckedThrowingContinuation { continuation in
        tinyASRQueue.async {
            do {
                let model = try Model(asrURL: asrURL, vadURL: vadURL, threads: 4)
                let words = try model.transcribe(fileURL: audioURL, language: language)
                continuation.resume(returning: words)
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
```

Call it from your application's async action with the URL of a local recording:

```swift
let words = try await transcribeBundledModels(audioURL: recordingURL, language: "ru")
print(Word.render(words))
for word in words {
    print(word.start, word.end, word.text)
}
```

For repeated recognition, retain and reuse the loaded `Model` instead of
initializing it for every recording. Model loading and inference are blocking;
keep them off the UI thread.

If you prefer downloading models at runtime instead of bundling them, your
app must own the download, integrity validation, decompression, updates and
storage (for example, in Application Support). Pass URLs of the fully
downloaded and decompressed local files to `Model(asrURL:vadURL:threads:)`;
the package provides no runtime downloader. Never pass the HTTPS model URLs
or the compressed `.gz` files directly to the native model initializer.

File decoding uses AVAudioFile and AVAudioConverter to feed bounded mono 16 kHz
PCM chunks. Memory required by returned words grows with the transcript.
The library does not transmit audio.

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

The benchmark executable and fixture generator are on the current `main` branch (not in the `v0.1.0` release tag). From a checkout of `main`, measure the Swift wrapper and bundled native TinyASR runtime in a Release build on macOS:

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

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The bundled native runtime is pinned to [c2e03f2](https://github.com/dkaraush/tinyasr/commit/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), after the upstream [relicense from GPL-v3 to Apache 2.0](https://github.com/dkaraush/tinyasr/commit/ded454fb883c967cbb970a866170ada4b7f85fc9). The download helper pins the [Apache-2.0 model license](https://huggingface.co/TelegramMessenger/TinyASR/blob/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/LICENSE). Silero VAD is MIT. Check the licenses for any other model revision or asset you distribute. No affiliation with Telegram.
