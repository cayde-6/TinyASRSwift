# Context biasing: paired mixed-language diagnostic

The TinyASR runtime already contains local context-biased decoding. The Swift
API exposes its native per-recognizer context setters and a convenience
glossary. This diagnostic measures the actual recognition output, not a
post-transcription word-replacement step.

We reused exactly the six synthetic Russian speech clips with English technical
terms from [the Whisper comparison](README.md). All fixture hashes matched
the original comparison. Each clip was independently decoded by the same
en-ru-uk model, forced Russian, beam width 4, four CPU threads, file
transcription on Apple M1 Pro. We passed the **same** list of 22 intended
technical phrases to each audio file in both hinted conditions. This list was
constructed from the test references, so this is a favorable **known-glossary
diagnostic**, not a blind accuracy estimate for arbitrary dictation. The
negative control provides a different list of 22 unrelated terms at the
stronger score.

| Configuration | Exact technical phrase hits (22 targets) | WER (74 words) | CER (400 chars) |
|---|---:|---:|---:|
| No context | 6/22 | 35.14% (26 errors) | 19.00% |
| Known glossary, native default score | 16/22 | 13.51% (10 errors) | 8.50% |
| Known glossary, exploratory score 3 | 18/22 | 9.46% (7 errors) | 4.25% |
| Unrelated glossary, score 3 | 6/22 | 35.14% (26 errors) | 19.00% |

Takeaways:

* With the known glossary, TinyASR recognized `GitHub Actions`, `Gradle`,
  `Xcode`, `benchmark`, and `TestFlight` canonically where some were missed
  without context. `SwiftUI` was still missed. Example: without context,
  “В GitHub Action сборка упала, потому что Грэдл не нашёл Android SDK.”
  With context, “В GitHub Actions сборка упала, потому что Gradle не нашёл Android SDK.”
* The unrelated glossary did not alter aggregate WER or insert any exact
  unrelated target phrase on these six examples. This is **not** evidence
  that a stronger bias can never cause false positives.
* The test audio is macOS Milena TTS, not recordings of real speakers. Strict
  canonical phrase matching penalizes transliteration (`бенчмарк` vs
  `benchmark`), token-boundary differences and mispronunciation. Context
  strength 3 was explored after the fact, not tuned independently or
  recommended universally. Streaming context is tested separately; these
  accuracy figures are specifically file mode, not streaming latency, phones
  or general real-world code-switch accuracy.

Baseline regression check: the previous unmodified CLI (commit
`c665e394035051a935b36ddd76f7b5655593c194`) and the new CLI produced identical
unhinted text on all six paired fixtures. On an independent synthetic Russian
sentence beginning “Привет, это пример распознавания речи на русском языке”,
both CLIs omitted the first greeting. This pre-existing recognition issue is
not addressed by the new context API.

[Raw report](results/context-bias.json) includes intended terms, all hypotheses,
source hashes and exact counts. No audio or weights are redistributed.

## Reproduce

Run from the package root on macOS, with FFmpeg and the Milena voice available:

```sh
./Scripts/download-models.sh en-ru-uk
swift build -c release --product tinyasr-transcribe
WORK="$(mktemp -d)"
BIN="$(swift build -c release --show-bin-path)/tinyasr-transcribe"
python3 Benchmarks/Comparison/context_bias.py "$WORK/fixtures" "$WORK/context-bias.json" \
  --generate --cli "$BIN" --model Models/en-ru-uk.tzf --vad Models/silero_vad.onnx
TINYASR_TEST_MODELS="$PWD/Models" \
  TINYASR_TEST_CONTEXT_AUDIO="$WORK/fixtures/mix02.wav" swift test
```

If the original comparison fixtures already exist, omit `--generate` and pass
their directory instead. Recreated voice audio may change with system/voice
updates; the report verifies whether the six hashes match the previous study.
The model-backed XCTest cases check both streaming and file context, including
installation, invalid values, clearing back to baseline, and recognition of the
known `GitHub Actions` / `Gradle` phrase.

The optional development CLI accepts a UTF-8 file with one term per line:

```sh
printf 'GitHub Actions\nGradle\nAndroid SDK\n' > "$WORK/hotwords.txt"
"$BIN" Models/en-ru-uk.tzf Models/silero_vad.onnx ru "$WORK/fixtures/mix02.wav" \
  --hotwords "$WORK/hotwords.txt"
```

## Explicit phrase follow-up (TinyASRSwift 0.3.0)

The new explicit C ABI bridge calls the existing Rust `set_context_phrases`
implementation directly instead of extracting candidates from title/caption/
description. The old `hotwords:` Swift initializer and CLI `--hotwords` retain
their existing raw-text extraction behavior. The new `phrases:` initializer
and CLI `--phrases` use an explicit list (maximum 64 inputs), subject to native
encoding, sequence-length and duplicate filtering. The language is unchanged.

We reran all six identical synthetic Milena clips with the same global known
22-term glossary, the same unrelated control glossary, and the same model
weights. All original four recognition configurations reproduced their
previous hypotheses exactly. This was not a new independent accuracy corpus.

| Decoder context | Canonical term hits | WER | CER |
|---|---:|---:|---:|
| None | 6/22 | 35.14% | 19.00% |
| Raw extraction, default 1.3 | 16/22 | 13.51% | 8.50% |
| Raw extraction, score 3 | 18/22 | 9.46% | 4.25% |
| Explicit phrases, default 1.3 | 16/22 | 14.86% | 8.25% |
| Explicit phrases, score 3 | 19/22 | 9.46% | 3.00% |
| Explicit unrelated glossary, score 3 | 6/22 | 35.14% | 19.00% |

Explicit phrases at score 3 matched one additional canonical technical term
compared with extraction at that score, without improving word error rate.
At default score they had equal canonical term hits but slightly higher WER.
The unrelated glossary control exactly reproduced the unhinted output on
these six clips, not proof of universal resistance to false positives. This
is a targeted synthetic, known-glossary diagnostic, not real code-switching
accuracy, nor a basis to recommend score 3 for all speech.

To reproduce using the same six fixture files and v0.3.0 Release CLI, run the
same command above with `--explicit-comparison` and write a distinct output
file. Full [raw numerical results and synthetic transcriptions](results/context-phrases.json).
