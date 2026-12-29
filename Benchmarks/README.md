# TinyASRSwift performance benchmark

The `tinyasr-benchmark` executable measures the public Swift APIs backed by the bundled native TinyASR library. It is an end-to-end **performance** microbenchmark, not a model accuracy evaluation. It does not calculate WER or compare recognizers.

## Reproduce

On macOS, from the package root:

```sh
./Scripts/download-models.sh en-ru-uk
./Scripts/make-benchmark-fixture.sh
swift build -c release --product tinyasr-benchmark
BIN="$(swift build -c release --show-bin-path)/tinyasr-benchmark"
"$BIN" Models/en-ru-uk.tzf Models/silero_vad.onnx en .build/benchmark/english.wav 1 5 200 > .build/benchmark/1-thread.json
"$BIN" Models/en-ru-uk.tzf Models/silero_vad.onnx en .build/benchmark/english.wav 4 5 200 > .build/benchmark/4-threads.json
```

The fixture script speaks [English.txt](English.txt) with macOS Samantha at 155 words/minute and converts the result to 16 kHz mono signed 16-bit PCM WAV. The voice must be installed; macOS and voice revisions can change the speech and its duration. The audio asset is generated locally rather than redistributed. A custom nonempty speech file in the same format and matching language is also supported. The benchmark loads streaming PCM into memory, so use a small test clip for comparable process-memory results.

Arguments after the file path are thread count (default 4), measured repeats (5), and streaming chunk length in milliseconds (200). Beam width is fixed at 4, low-CPU mode is disabled, and the paragraph model is not used. Output is JSON; audio, recognized text, and local file paths are not logged.

## What is measured

- **Model load:** wall-clock time to instantiate `Model` including native model load and thread configuration, repeated for each selected thread count. The first run is not necessarily cold; caches are not flushed.
- **File recognition:** wall-clock time for `Model.transcribe(fileURL:language:beamWidth:)` including recognizer setup, audio file open/decoding, AVFoundation conversion (already 16 kHz mono in this fixture), native inference, Swift validation and JSON word decoding, and finalization.
- **Streaming recognition:** wall-clock time to create a session, feed pre-decoded Float32 chunks as quickly as possible, consume commit/replace events, and finish. This does **not** include audio capture, real-time sleeps, or audio preparation. Per-push latency measures the synchronous Swift `push` call inclusive of validation and JSON decoding, but not subsequent application-level event handling. Finalization latency measures `finish`. The first-commit input time is the cumulative number of seconds of audio fed when the first committed or replaced word is observed; it is not a wall-clock microphone latency.
- **Peak RSS:** macOS `getrusage(RUSAGE_SELF).ru_maxrss` in bytes for the benchmark process as sampled just before JSON serialization, including both recognition modes, the preloaded PCM fixture and warm-ups. This is not per-model allocated memory or isolated inference memory.
- **Real-time factor (RTF):** elapsed recognition seconds / duration seconds. Lower is faster; its reciprocal is the audio-duration/wall-clock speed multiplier. For example, RTF 0.10 means processing takes 10% of audio duration (10× real-time).

One recognition warm-up per mode is discarded. Fresh recognizers are created for the measured samples, alternating file and streaming on the last loaded model. Raw runs and min/median/p95/max distributions are emitted. Percentiles use nearest rank; with only five repeats, p95 of the total runtime equals the maximum. The streaming per-run push percentiles are based on all chunks in that run, not on a distribution of repeated-run medians. Recognition must produce at least one word in every run or the command fails instead of reporting misleading timings for silent/no-output processing.

## Example local results

Measured on December 29, 2026 using an Apple M1 Pro (10 CPU cores, 32 GiB RAM), arm64 macOS 27.3.1 (26C91), Xcode 27.3, Swift 6.4.4 compiler in the package's Swift 5 language mode, Release build, native API v10. Both measurements used the pinned English/Russian/Ukrainian pack, Silero VAD, language `en`, and the same generated 35.104-second fixture. Five measured samples per mode/configuration.

| Metric | 1 thread | 4 threads |
|---|---:|---:|
| Model load median | 121 ms | 118 ms |
| File recognition median (min–max) | 1.023 s (0.995–1.045) | 0.579 s (0.525–0.788) |
| File recognition RTF / speed | 0.0291 / 34.3× | 0.0165 / 60.7× |
| Streaming recognition median (min–max) | 12.764 s (12.663–13.001) | 8.664 s (8.452–9.087) |
| Streaming RTF / speed | 0.3636 / 2.75× | 0.2468 / 4.05× |
| Median of per-run median push latencies | 68.4 ms | 52.1 ms |
| Median of per-run p95 push latencies | 195.4 ms | 117.9 ms |
| Median finalization | 179.3 ms | 108.3 ms |
| First commit input time (all runs) | 5.4 s | 5.4 s |
| Process peak RSS | 350.3 MiB | 321.5 MiB |

Raw reports: [1 thread](results/m1-pro-1.json), [4 threads](results/m1-pro-4.json).

Using four threads, the file mode recognized 35 seconds of speech in approximately 0.58 seconds, while the streaming mode consumed the same prerecorded PCM without real-time pacing in about 8.66 seconds. Although the median per-run p95 push time stayed below the 200 ms chunk interval, occasional individual pushes exceeded 200 ms; this is not evidence of hard real-time guarantees. The native recognizer produced 98 file words and 97–98 committed streaming words per run; nonempty output is a sanity check, not a transcription-quality metric. Darwin's separate `/usr/bin/time -l` peak memory-footprint measurement was approximately 69.2 MiB for one thread and 115.8 MiB for four threads; RSS is a different statistic and cannot be read as model-only memory.

The host was in ordinary shared use, without CPU affinity, temperature or background-load isolation. The two configurations ran sequentially (one thread first); a brief Gradle configuration overlapped the end of the four-thread run. These are illustrative local observations, not controlled comparisons or promises of device performance. No physical iOS or Android performance, battery impact, long-recording behavior, or WER was measured. Results depend on language, fixture, chunk size, text density, host, models and native build.

For fixture identity and verification, the SHA-256 values from the measured run were:

```text
10993fa78a9da1485491b13cd57b09e20f0076c9b6beba8771c13d354dccb4a2  english.wav
78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69  en-ru-uk.tzf
f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  silero_vad.onnx
```

The model revision is `0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239`; the native source revision was `c2e03f26442ab2e4b9e14c3919a85eede2f86d84`. The file/streaming performance reported here includes the Swift wrapper, not the upstream model-card benchmark. No downloaded model files are checked in.
