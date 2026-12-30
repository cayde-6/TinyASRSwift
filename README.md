# TinyASRSwift

[![CI](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml/badge.svg)](https://github.com/cayde-6/TinyASRSwift/actions/workflows/ci.yml)

Native Swift speech recognition for **iOS 15+ and macOS 12+**, powered by
[Telegram's TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) by
[Dmitro Karaush](https://github.com/dkaraush/tinyasr).

**Use TinyASR directly inside your iPhone, iPad or Mac app.** Add the Swift
package, supply two local model files, and call Swift APIs. The inference
engine is precompiled in an XCFramework; your app does not need Python,
shell scripts, a Rust toolchain, a server or an API key. Recognition runs
offline once the model files are available.

The package supports file and streaming recognition, typed events and word
timestamps. Android developers can use the companion
[TinyASRAndroid](https://github.com/cayde-6/TinyASRAndroid) library.

## Quick Start

### 1. Add TinyASR to your app

In Xcode, choose **File → Add Package Dependencies…**, enter
`https://github.com/cayde-6/TinyASRSwift.git`, select version **0.3.0**
(or a compatible version), and add the **TinyASR** library product to your
app target.

For a project managed by Swift Package Manager, add the package and product to
your existing `Package.swift`:

```swift
// Inside Package(...), in dependencies:
.package(url: "https://github.com/cayde-6/TinyASRSwift.git", from: "0.3.0")

// Inside your application/executable target's dependencies:
.product(name: "TinyASR", package: "TinyASRSwift")
```

The XCFramework already contains native code for iOS device (arm64), iOS
Simulator (arm64 and x86_64) and macOS (arm64 and x86_64). Use Xcode 15+
(Swift 5.9) or a newer toolchain. No native engine build is required.

### 2. Provide two local model files

The model weights are not part of the Swift package. For English, Russian
and Ukrainian, obtain these two files from the pinned upstream revision:

| Download | Decompressed file used by your app |
|---|---|
| [Language pack (.gz)](https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/en-ru-uk.tzf.gz) | `en-ru-uk.tzf` |
| [Silero VAD (.gz)](https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models/silero_vad.onnx.gz) | `silero_vad.onnx` |

Download and decompress them on your development Mac (Archive Utility can
open gzip files), or use the
[optional developer download helper](#prepare-model-files-on-your-mac).
You can then bundle them in Xcode as shown in the next step.

If you prefer downloading models at runtime instead of bundling them, your
app must own the download, integrity validation, decompression, updates and
storage (for example, in Application Support). Pass URLs of the fully
downloaded and decompressed local files to `Model(asrURL:vadURL:threads:)`;
the package provides no runtime downloader. Never pass the HTTPS model URLs
or the compressed `.gz` files directly to the native model initializer.

Pass the explicit recognition language (`en`, `ru` or `uk` for this
pack). Other [language packs](https://huggingface.co/TelegramMessenger/TinyASR/tree/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models)
are available; for example, `bg-sr-hr-bs-sl-mk` includes Serbian (`sr` for
Cyrillic and `sr_latn` for Latin). Inspect `model.languages` for the exact
codes supported by the selected pack. Automatic language identification is
not included.

### 3. Bundle the models and call Swift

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

## Context biasing (hotwords)

Requires TinyASRSwift 0.2.0 or newer (the 0.1.0 API did not expose decoder context). Supply a concise local glossary of
expected terms (product names, contact names, technical vocabulary):

```swift
let context = RecognitionContext(hotwords: [
    "GitHub Actions", "Gradle", "Android SDK", "SwiftUI"
])
let words = try model.transcribe(fileURL: audioURL, language: "ru", context: context)

let session = try model.makeStreamingRecognizer(language: "ru", context: context)
// Or replace the hint before feeding the next audio:
try session.setContext(RecognitionContext(title: "TinyASRSwift", description: "Swift package", caption: "Whisper"))
// Pass nil to clear the hint:
try session.setContext(nil)
```

The PCM file API also accepts `makeFileRecognizer(language:context:)` and
`setContext(_:)`. The native engine copies contextual candidates during the call;
the Swift wrapper serializes context updates with recognition and rejects updates
after finishing. Set hints before the first audio push for predictable behavior.
Calls without context still work exactly as before.

A list of hotwords is presented as highest-priority raw title text, with separators
between phrases; it is **not** an exact phrase dictionary. The pinned TinyASR
decoder extracts and ranks up to 32 candidates based on vocabulary rarity, with
title > caption > description. Common/short/unencodable words can be filtered,
and only candidates encodable in the selected language's vocabulary can be
used. Streaming bias applies to full-context re-decodes rather than every
provisional partial. Context does not switch languages or guarantee correct
recognition. The decoder remains completely local.

Use the native default bias score (`nil`) first. An explicit score must be
finite and positive (e.g. `RecognitionContext(hotwords: terms, score: 3)`).
Stronger bias may introduce wrong terms, and should be validated on negative
examples. The wrapper rejects embedded NUL characters in source text.
See the [paired synthetic glossary diagnostic](Benchmarks/Comparison/CONTEXT_BIAS.md)
for measured before/after examples and limitations.

### Explicit phrases (0.3.0+)

Version 0.3.0 exposes the native Rust decoder's explicit phrase API through
a small additive C ABI bridge. Use this instead of raw-text extraction when
you already know the intended glossary:

```swift
let context = RecognitionContext(phrases: [
    "GitHub Actions", "Gradle", "Android SDK"
])
let words = try model.transcribe(fileURL: audioURL, language: "ru", context: context)
let session = try model.makeStreamingRecognizer(language: "ru", context: context)
try session.setContextPhrases(["GitHub Actions", "SwiftUI"], score: 3)
// Both an empty explicit list and nil context clear the hint.
try session.setContextPhrases([])
try session.setContext(nil)
```

`RecognitionContext(hotwords:)` remains the 0.2.0 raw-text extraction path.
The two paths are alternatives, not combined glossaries. Explicit lists accept
at most **64 input phrases**; the pinned native engine trims empties, attempts
case variants, deduplicates token sequences and accepts only encodable
sequences of 2–12 pieces in the selected language. The limit is on supplied
inputs, not guaranteed active phrases. Default score is **1.3**, and larger
scores may introduce false matches. This is still decoder biasing, not a hard
vocabulary or language switch. File recognizers support the same setter.

The C functions `tinyasr_session_set_context_phrases` and
`tinyasr_file_set_context_phrases` accept a UTF-8 C string pointer array, count,
and score; status 1 indicates structurally valid input, not that every phrase
was usable. Status 0 leaves the previous graph unchanged. The pointers are
only borrowed for the call. A valid count of zero clears the graph. Native
model-format API version remains 10; the added symbols are provided by this
wrapper's patched XCFramework, not by unmodified upstream v10 binaries.
See [the pinned source patch](ThirdParty/TinyASR/explicit-context-phrases.patch) and [paired explicit phrase diagnostic](Benchmarks/Comparison/CONTEXT_BIAS.md#explicit-phrase-follow-up-tinyasrswift-030).

## Validation

- Native API version 10; macOS arm64, iOS arm64 and iOS simulator builds are supported by the prebuilt slices.
- Sixteen tests passed locally on Apple Silicon macOS and an iOS simulator, with all fixture environment variables set. They cover file/streaming inference, both Serbian scripts, context validation, actual mixed-speech biasing and clearing context, and direct C phrase ABI validation. No physical iPhone inference or Intel execution has been tested. These are functional smoke tests, not independent accuracy benchmarks.
- Separate SwiftPM consumers have tested the 0.1.0 quick start and 0.2.0 raw-context biasing. For 0.3.0, a Swift 6 consumer ran actual explicit phrase inference with local model files.
- The Rust library and headers are pinned to [upstream c2e03f2](https://github.com/dkaraush/tinyasr/commit/c2e03f26442ab2e4b9e14c3919a85eede2f86d84).

## Developer tools (optional)

These commands run on a developer's Mac, not inside an iOS or macOS app.
They prepare model files, exercise the test CLI, benchmark the library, or
rebuild the native engine. They are not required for application inference.

### Prepare model files on your Mac

Open Terminal on your Mac. Make a separate checkout of the published release
outside your app's repository so you can use its exact download helper:

```sh
git clone --branch v0.3.0 --depth 1 https://github.com/cayde-6/TinyASRSwift.git TinyASRSwift-quickstart
cd TinyASRSwift-quickstart
git rev-parse HEAD
# Expected: f85bf5ba860e70cf0ba51b54688661e005a03873

./Scripts/download-models.sh en-ru-uk
ls -lh Models/en-ru-uk.tzf Models/silero_vad.onnx
```

The [tagged helper](https://github.com/cayde-6/TinyASRSwift/blob/v0.3.0/Scripts/download-models.sh)
downloads and decompresses the two pinned files into `Models/`. Verify
the **decompressed** files against the SHA-256 values for this model revision:

```sh
shasum -a 256 Models/en-ru-uk.tzf Models/silero_vad.onnx
# 78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69  Models/en-ru-uk.tzf
# f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  Models/silero_vad.onnx
```

For a different language pack, change the helper argument (for example,
`./Scripts/download-models.sh bg-sr-hr-bs-sl-mk` for the South Slavic pack).

### Smoke-test offline recognition on macOS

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

For an existing recording:

```sh
swift run -c release tinyasr-transcribe Models/en-ru-uk.tzf Models/silero_vad.onnx en recording.wav
```

### Performance benchmark

The benchmark executable and fixture generator are included in v0.2.0. From a checkout of v0.2.0 or later, measure the Swift wrapper and bundled native TinyASR runtime in a Release build on macOS:

```sh
./Scripts/download-models.sh en-ru-uk
./Scripts/make-benchmark-fixture.sh
swift run -c release tinyasr-benchmark Models/en-ru-uk.tzf Models/silero_vad.onnx en .build/benchmark/english.wav 4 5 200
```

A local Apple M1 Pro run (35.1 s of synthetic English speech, four threads, five measured samples) produced a median file transcription time of **0.579 s (60.7× real-time)** and an offline-fed streaming time of **8.664 s (4.05×)**. These are illustrative host-specific measurements, not accuracy or physical-device results.

The benchmark reports initialization, file and streaming recognition latency, real-time factors, streaming chunk latency, and peak process resident memory as JSON. See [methodology, measurements and limitations](Benchmarks/README.md).

See also the [Russian accuracy comparison with Whisper tiny and small Q5_1](Benchmarks/Comparison/README.md), including selected human-read FLEURS audio, a five-minute composite, and separate synthetic proper-name and code-switch diagnostics.

### Rebuild the native library from source

The XCFramework contains the pinned upstream runtime (no additional Rust dependencies). To rebuild on macOS, install Xcode and Rust via [rustup](https://rustup.rs), then:

```sh
./Scripts/build-xcframework.sh
swift test
```

The optional context speech tests use `TINYASR_TEST_CONTEXT_AUDIO` with the mixed Russian/English fixture documented in the [context diagnostic](Benchmarks/Comparison/CONTEXT_BIAS.md).

Enable model-backed tests by setting `TINYASR_TEST_MODELS` to the absolute path of your unpacked models directory and optionally `TINYASR_TEST_AUDIO` to an English recording beginning with "Hello", and `TINYASR_TEST_PCM` to a 16 kHz mono WAV with that same opening. See [upstream model card](https://huggingface.co/TelegramMessenger/TinyASR) for the full accuracy benchmark.

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE). The bundled native runtime is pinned to [c2e03f2](https://github.com/dkaraush/tinyasr/commit/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), after the upstream [relicense from GPL-v3 to Apache 2.0](https://github.com/dkaraush/tinyasr/commit/ded454fb883c967cbb970a866170ada4b7f85fc9). The download helper pins the [Apache-2.0 model license](https://huggingface.co/TelegramMessenger/TinyASR/blob/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/LICENSE). Silero VAD is MIT. Check the licenses for any other model revision or asset you distribute. No affiliation with Telegram.
