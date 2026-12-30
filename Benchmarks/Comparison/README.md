# Russian ASR accuracy: TinyASR vs Whisper
This is a small reproducible local experiment, not a comprehensive benchmark of all Whisper variants or a mobile performance claim. No private recordings, cloud service, or paid API are used.

## Data

* **Real read speech**: 32 distinct randomly selected prompt IDs from Russian FLEURS test split (775 recordings; only 3–45 s audio eligible), seed 20261230. 374.52 seconds of audio. The original public dataset includes human recordings of translated prompts, not spontaneous conversations or noisy meetings. Source: Google Research and FLEURS contributors, [FLEURS](https://huggingface.co/datasets/google/fleurs), CC BY 4.0 ([license](https://creativecommons.org/licenses/by/4.0/)). Source paper: [Conneau et al. (2022), FLEURS: Few-shot Learning Evaluation of Universal Representations of Speech](https://arxiv.org/abs/2205.12446). Audio and reference text come from the Russian test split of the pinned revision below; our resampling and concatenation are modifications. Training-set overlap is unknown. The source reference text reproduced in the result JSON remains CC BY 4.0; see [data attribution](NOTICE.md).
* **Long composite**: 303.42 seconds assembled in selection order from 25 of the above clips, with 0.4 seconds of inserted silence between complete clips. This tests long input handling; it is **not** a natural five-minute conversation and is not pooled with the independent short-clip result.
* **Synthetic diagnostics**: 5 Russian-name/location and 6 Russian/English technical-term sentences in [stress.json](stress.json), spoken by macOS Milena at 155 words/minute. Sentences are invented, not descriptions of real meetings. TTS rendering and pronunciation of English names vary by system/voice. This is not real human code-switch audio and should not be used as evidence of general accuracy for either category. WER is sensitive to Latin versus Cyrillic spellings and word-boundary changes even when a term is recognizable.
* All audio is converted through FFmpeg to 16 kHz, mono, PCM signed 16-bit WAV. The scripts do not distribute the source dataset, models or recordings. Recreated TTS bytes may differ by voice revision; consult measured per-fixture hashes.

## Models and method

- TinyASRSwift commit `a7ccd39cc28d10918845ee725581536dba7a258f`, en-ru-uk multilingual language pack + Silero VAD, pinned as described in the performance benchmark, native v10, forced Russian, beam 4, four CPU threads. Public file transcription API via Release CLI.
- OpenAI Whisper multilingual **tiny** (F16 weights in GGML, non-English-only, 74.09 MiB) and **small-q5_1** (quantized Q5_1 weights, approximately 181 MiB), official converted weights from [whisper.cpp model repository](https://huggingface.co/ggerganov/whisper.cpp). [whisper.cpp v1.9.6](https://github.com/ggml-org/whisper.cpp/tree/v1.9.6), commit `96ec4d9823e9d0211944172da35f9f29134af990`, compiled Release with Metal enabled; logs verified the M1 Pro GPU. Forced Russian transcription, four threads, no prompt, no external VAD (default). Both matched beam 4 / best-of 4 with temperature fallback disabled, and a separate upstream-default decoding control (beam 5, best-of 5, fallback enabled). These are practical model/runtime configurations, not an equal-compute architecture comparison.
- Every WAV is fed unchanged to all recognizers. No translations, no post-correction or prompts. Exact normalized WER is summed Levenshtein word edits (substitutions, deletions, insertions) / summed reference words; CER similarly over characters excluding whitespace. NFKC, casefold, ё→е, punctuation separates tokens, numbers retained (not expanded), no cross-script normalization. Numbers, recognizable transliterations and formatting may contribute errors. The denominator and raw hypotheses are included in results.
- End-to-end time is from launch to exit of a fresh process per audio file, **including model loading, audio decoding, transcription and output**. Model caches not flushed; first Metal shader compilation may be slower. Peak RSS measured by Darwin /usr/bin/time -l and includes runtime, model and buffers; not comparable to GPU allocations, model size or measured battery usage. Timings are illustrative one-run observations on a regular shared-use Mac, sequential model runs; not isolated throughput guarantees. TinyASR CPU, Whisper GPU. The output includes per-file timings.
- Host: Apple M1 Pro, 10 CPU cores, 32 GiB RAM; macOS 27.3.1 (26C91). No physical iOS/Android accuracy, latency, battery, or CPU-load results.

## Reproduce

From the TinyASRSwift repository root on macOS:

```sh
# Use a disposable work directory; no system-wide Python packages needed.
WORK="$(mktemp -d)"
python3 -m venv "$WORK/venv"
"$WORK/venv/bin/pip" install pyarrow==27.0.0

git clone --depth 1 --branch v1.9.6 https://github.com/ggml-org/whisper.cpp.git "$WORK/whisper.cpp"
cmake -S "$WORK/whisper.cpp" -B "$WORK/whisper.cpp/build" -DCMAKE_BUILD_TYPE=Release -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_SERVER=OFF -DGGML_METAL=ON
cmake --build "$WORK/whisper.cpp/build" --target whisper-cli -j 6
mkdir -p "$WORK/models"
curl -fL https://huggingface.co/datasets/google/fleurs/resolve/8d6448449ef85cacf10301f85c215be519e08061/ru_ru/test-00000-of-00001.parquet -o "$WORK/fleurs-test.parquet"
curl -fL https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin -o "$WORK/models/ggml-tiny.bin"
curl -fL https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin -o "$WORK/models/ggml-small-q5_1.bin"
./Scripts/download-models.sh en-ru-uk
swift build -c release --product tinyasr-transcribe
"$WORK/venv/bin/python" Benchmarks/Comparison/prepare.py "$WORK/fleurs-test.parquet" "$WORK/fixtures"
BIN="$(swift build -c release --show-bin-path)/tinyasr-transcribe"
"$WORK/venv/bin/python" Benchmarks/Comparison/compare.py "$WORK/fixtures" "$WORK/matched" --tiny-cli "$BIN" --tiny-model "$PWD/Models/en-ru-uk.tzf" --vad "$PWD/Models/silero_vad.onnx" --whisper-cli "$WORK/whisper.cpp/build/bin/whisper-cli" --whisper "$WORK/models/ggml-tiny.bin" "$WORK/models/ggml-small-q5_1.bin"
"$WORK/venv/bin/python" Benchmarks/Comparison/compare.py "$WORK/fixtures" "$WORK/whisper-default" --tiny-cli "$BIN" --tiny-model "$PWD/Models/en-ru-uk.tzf" --vad "$PWD/Models/silero_vad.onnx" --whisper-cli "$WORK/whisper.cpp/build/bin/whisper-cli" --whisper "$WORK/models/ggml-tiny.bin" "$WORK/models/ggml-small-q5_1.bin" --only whisper --default-whisper
```

Validate downloads against measured SHA-256:
```text
1e5bbee150c05a219c6c318e95d765886d34b4d179e8ab06dbecdb2791ac9a5d  fleurs-test.parquet
be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21  ggml-tiny.bin
ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb  ggml-small-q5_1.bin
78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69  en-ru-uk.tzf
f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31  silero_vad.onnx
```

## Results (December 30, 2026)

Main comparison: TinyASR beam 4 vs Whisper default decoding (beam 5, best-of 5, temperature fallback enabled). Lower WER/CER is better.

| Recognizer | Weights (MiB) | FLEURS WER, 663 words | FLEURS CER, 3953 chars | 32-file elapsed | Long composite WER, 517 words | 303.42 s file elapsed | Long process peak RSS |
|---|---:|---:|---:|---:|---:|---:|---:|
| TinyASR | 36.49 | 7.09% (47) | 2.40% | 7.62 s | 8.51% (44) | 2.95 s | 227.6 MiB |
| Whisper tiny F16 | 74.09 | 29.86% (198) | 7.82% | 11.29 s | 49.52% (256) | 5.30 s | 341.7 MiB |
| Whisper small Q5_1 | 181.28 | 10.71% (71) | 3.26% | 24.16 s | 26.89% (139) | 11.10 s | 595.7 MiB |

TinyASR weights exclude a separate 2.10 MiB VAD. Its measured desktop file mode is faster and uses less process RSS than these particular Whisper configurations; elapsed time includes model-loading and startup overhead, and Whisper used GPU while TinyASR used CPU. These results don't establish mobile battery use, microphone latency, or like-for-like compute efficiency.

The 303.42 s input is a concatenation of 25 human read-speech clips, not natural continuous discourse. It shares clips with the short set, so do not pool the rows. The Whisper outputs exhibited dropped spans and repetitions on this particular composite; the small model's 26.89% WER includes 92 deletions, not solely substitutions. See transcripts in the report rather than treating that WER as a typical meeting error rate.

### Synthetic proper-name and code-switch diagnostic

Strict full-phrase matches apply the same tokenizer as WER. All entries are TTS, not human recordings. Whole-sentence WER (including all non-target words) and exact target hits (14 deliberately chosen names/locations, 22 deliberately chosen English terms) are different metrics.

| Recognizer | Names WER (53 words) | Exact name/location hits | Code-switch WER (74 words) | Exact technical term hits |
|---|---:|---:|---:|---:|
| TinyASR | 5.66% | 12/14 | 35.14% | 6/22 |
| Whisper tiny F16 | 39.62% | 4/14 | 59.46% | 1/22 |
| Whisper small Q5_1 | 11.32% | 12/14 | 18.92% | 13/22 |


TinyASR and Whisper small each matched 12 of 14 full names/locations. For the technical terms TinyASR matched only 6/22, Whisper small 13/22. TinyASR sometimes transliterated terms to Cyrillic rather than preserving canonical Latin spellings; both models struggled with terms like SwiftUI, and the single Russian TTS voice can distort their pronunciation. This is a strict orthography diagnostic, not a general human code-switch accuracy estimate.

### Matched decoding control

Same fixtures, Whisper beam 4 / best-of 4, temperature fallback disabled, TinyASR unchanged. Useful to show that choices in decoding configuration can change results; the standard Whisper configuration above is the primary comparison.

| Recognizer | FLEURS WER | Composite WER | Synthetic code-switch WER |
|---|---:|---:|---:|
| TinyASR | 7.09% | 8.51% | 35.14% |
| Whisper tiny F16 | 30.62% | 49.32% | 56.76% |
| Whisper small Q5_1 | 12.22% | 27.85% | 31.08% |


**Interpretation:** TinyASR had lower normalized WER on these 32 Russian FLEURS clips than either tested Whisper variant, and retained accuracy better on the long composite. Whisper small had clearly better canonical English technical-term matches in the synthetic test. This does not imply that TinyASR is better than all Whisper models or generally more accurate in all Russian usage; Whisper base/medium/large/turbo and full-precision small were not tested. A larger held-out Russian corpus, spontaneous speech with human reference annotations, physical device measurements and controlled repeated timings are natural follow-ups.

For a separate follow-up using the same six synthetic mixed-language clips with and without TinyASR context hints, see [Context biasing: paired mixed-language diagnostic](CONTEXT_BIAS.md).

Raw machine-readable outputs: [Matched decoding](results/matched-beam4.json), [Whisper default control](results/whisper-default.json), [Synthetic target hit details](results/synthetic-targets.json). Source test manifest and reference audio hashes included per record. To regenerate the diagnostic hit report, run `python3 Benchmarks/Comparison/diagnostics.py Benchmarks/Comparison/results/matched-beam4.json Benchmarks/Comparison/results/whisper-default.json` (for new runs, choose distinct report filenames). Model weights, datasets and source audio files are not shipped.

For a larger follow-up on real telephone-channel speech (180 public RESON test utterances, 32m28s, 5 recognizers), see [Russian telephone-channel ASR comparison](TELEPHONE.md). These are segmented excerpts, not full calls.
