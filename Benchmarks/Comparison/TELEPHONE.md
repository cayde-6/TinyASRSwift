# Russian telephone-channel speech: a paired local ASR comparison

Follow-up to the [Russian FLEURS and synthetic stress test](README.md). The earlier
FLEURS result was read speech rather than telephone conversation. Here every
model receives the same public telephone-channel recordings and the same
reference annotations. No private calls, paid APIs, or cloud inference are used.

## Data and provenance

[MWS RESON ASR OSD](https://huggingface.co/datasets/MTSAIR/mws-reson-asr-osd)
(MTS AI Research, MIT License, © 2026 MTS AI), revision
`21301635963415883d3868fd88b26d1df19881e9`. The publisher describes the
General domain as conversational telephone speech: support requests, automated
notifications and everyday calls, with speech disfluencies, names and loanwords.
The source describes the noisy condition as including overlapping/background
speech and other interference. The data card specifies 8 kHz mono 16-bit PCM
and machine/expert annotations. It does not document every recording's capture
and consent procedure or clearly establish whether it comes from a particular
live call, so we cannot make those additional claims. This is **telephone-channel
utterances**, not a set of unsegmented full calls or synthetic audio generated
for this experiment. The dataset's numeric-specific subsets are excluded.

- 90 of 4,481 General quietly test recordings; 90 of 4,640 General noisily.
- Order each subset by SHA-256 of `20261230:<condition>:<published-row-id>`; take
  first 90 without replacement. Sample chosen without looking at recognition
  performance. Source metadata hashes and measured source/WAV hashes are
  recorded. We did not enforce speaker disjointness or deduplicate by underlying
  call; training overlap is unknown.
- 180 clips; total 1,948.2435 seconds (**32m28.24s**). Quiet: 971.17625 s; noisy:
  977.06725 s. Clip range 7.23–22.83 s; median 10.065 s in either condition.
- The source explicitly says quiet/noisy are **not paired versions of the same
  utterances**. Compare results across conditions; their difference is not a
  controlled causal estimate of the effect of noise.
- All source files are verified 8 kHz, mono, 16-bit PCM WAV, then converted
  with FFmpeg 9.1 to 16 kHz mono signed 16-bit PCM WAV for the model input.
  No denoising, volume normalization, synthetic noise, or additional silence
  is applied. Upsampling does not restore telephone-bandwidth information.

## Models and scoring

- TinyASRSwift v0.2.0, `d47a76ea1c6908504d5ff54be8f3ea70c2d7c307`, local
  Release CLI, en-ru-uk language pack and Silero VAD, forced Russian, beam 4,
  4 CPU threads, **no context hints**.
- Whisper.cpp v1.9.6 (`96ec4d9823e9d0211944172da35f9f29134af990`),
  official converted multilingual Whisper Tiny F16, Small Q5_1 and Large-v3-turbo Q5_0. Default
  Metal backend, 4 threads, forced Russian, beam 5 / best-of 5 / default
  temperature fallback enabled, no prompt, no external VAD.
- GigaAM official repository [salute-developers/GigaAM](https://github.com/salute-developers/GigaAM)
  revision `323ca6982c2238f9a7dd728e769dce09e1bcb908`, `v3_rnnt` in
  PyTorch 2.16.0/Torchaudio 2.11.1, CPU FP32, 4 intra-op threads and 1 inter-op
  thread, MKLDNN disabled (LSTM primitive failed on this setup with it enabled).
  This is the spoken-form Russian-only RNNT model, not v3 E2E; no external VAD
  for these short clips. Official checkpoint MD5 verified by the loader.
- Micro-averaged WER = summed Levenshtein word edits (substitutions + deletions
  + insertions) divided by summed reference words. We report **both** source
  reference columns: spoken-form `text` and written-form `e2e_text`. For
  direct interpretability against the publisher baselines, spoken form is
  primary; written form captures formatting/orthography and penalizes raw
  transcriptions for not producing written numerals/Latin names.
- Normalize both strings identically: NFKC/casefold, ё→е, punctuation and
  other separators split into words, discard exact filler tokens ээ/аа/мм.
  No cross-script mapping or digit-to-word conversion. This follows the
  dataset card's intent but is not a bit-for-bit reproduction of RESON's
  default metrics pipeline. Our Unicode tokenizer and deterministic
  minimum-edit tie-break (fewer substitutions, then fewer deletions/insertions)
  can differ from its punctuation handling and JiWER edit alignment.
- Deletion rate = D / reference words and deletion share = D / all word edits.
  A deletion is an alignment edit, **not proof** that VAD discarded speech.
  Inspection of audio, VAD boundaries and decoder outputs is needed to attribute
  causality. Counts can differ across minimum-cost alignments.
- Apple M1 Pro, 10 CPU cores, 32 GiB RAM, macOS 27.3.1 (26C91). TinyASR/Whisper
  run a fresh process per clip (including model load and file I/O). GigaAM
  loads model once and times each transcription independently; its startup
  time is separate. Models ran on shared-use Mac, with Whisper and GigaAM runs
  overlapping, so timings are illustrative and **not equal-compute throughput
  comparisons**. No mobile-device latency, battery, or RAM measured.

## Reproduce

From the repo root on macOS, with FFmpeg, CMake and Python installed. Starting
from TinyASRSwift v0.2.0, make this report's script available (it was added
after the release). A disposable working directory contains audio and reference
text; keep it local and do not commit it.

```sh
WORK="$(mktemp -d)"
python3 Benchmarks/Comparison/telephone.py prepare "$WORK/fixtures"

git clone --depth 1 --branch v1.9.6 https://github.com/ggml-org/whisper.cpp.git "$WORK/whisper.cpp"
cmake -S "$WORK/whisper.cpp" -B "$WORK/whisper.cpp/build" -DCMAKE_BUILD_TYPE=Release -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_SERVER=OFF -DGGML_METAL=ON
cmake --build "$WORK/whisper.cpp/build" --target whisper-cli -j 6
mkdir -p "$WORK/models"
for MODEL in ggml-tiny ggml-small-q5_1 ggml-large-v3-turbo-q5_0; do
  curl -fL "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL.bin" -o "$WORK/models/$MODEL.bin"
done
./Scripts/download-models.sh en-ru-uk
swift build -c release --product tinyasr-transcribe
BIN="$(swift build -c release --show-bin-path)/tinyasr-transcribe"
python3 Benchmarks/Comparison/telephone.py run "$WORK/fixtures" "$WORK/tinyasr" --engine tinyasr --cli "$BIN" --model "$PWD/Models/en-ru-uk.tzf" --vad "$PWD/Models/silero_vad.onnx"
for MODEL in ggml-tiny ggml-small-q5_1 ggml-large-v3-turbo-q5_0; do
  python3 Benchmarks/Comparison/telephone.py run "$WORK/fixtures" "$WORK/$MODEL" --engine whisper --cli "$WORK/whisper.cpp/build/bin/whisper-cli" --model "$WORK/models/$MODEL.bin"
done

git clone https://github.com/salute-developers/GigaAM.git "$WORK/gigaam"
git -C "$WORK/gigaam" checkout 323ca6982c2238f9a7dd728e769dce09e1bcb908
python3.12 -m venv "$WORK/venv"
"$WORK/venv/bin/pip" install -e "$WORK/gigaam[torch]" torch==2.16.0 torchaudio==2.11.1
"$WORK/venv/bin/python" Benchmarks/Comparison/telephone.py run "$WORK/fixtures" "$WORK/gigaam-v3" --engine gigaam --gigaam-model v3_rnnt --gigaam-cache "$WORK/giga-models"
```

The script publishes no source text, audio, or hypotheses: only opaque per-row
keys, numerical counts, timing and reproducibility hashes. Whisper CLI output
files are deleted after scoring. Whisper output is decoded as UTF-8 with replacement for malformed bytes (one Tiny stdout stream contained a malformed byte; its text file is scored). Results are written only after all clips
complete; partial runs are explicitly marked. Model file hashes are in each
report. Citation:

```bibtex
@misc{mws_reson_asr_osd_2026,
  title={MWS RESON ASR OSD: A Russian Telephone-Channel ASR Benchmark},
  author={MTS AI Research},
  organization={MTSAIR},
  year={2026},
  url={https://huggingface.co/datasets/MTSAIR/mws-reson-asr-osd}
}
```

Dataset license: [MIT](https://github.com/mts-ai/RESON/blob/main/LICENSE).
Model licenses are separate; see each upstream model.

## Results (December 30, 2026)

All 180 clips. Spoken reference: 918 quiet + 1,014 noisy = 1,932 words.
Written reference: 917 quiet + 1,003 noisy = 1,920 words. WER and deletion
rates are micro-averaged, not arithmetic averages of the condition scores.

| Recognizer | Quiet spoken WER | Noisy spoken WER | All spoken WER | S / D / I | Deletion rate | Deletion share | All written WER | Timed elapsed | RTF |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| TinyASR v0.2.0 | 14.81% | 33.33% | 24.53% | 240 / 184 / 50 | 9.52% | 38.82% | 23.23% | 40.30 s | 0.0207 |
| Whisper Tiny F16 | 56.54% | 82.05% | 69.93% | 979 / 129 / 243 | 6.68% | 9.55% | 69.79% | 98.89 s | 0.0508 |
| Whisper Small Q5_1 | 27.02% | 46.35% | 37.16% | 528 / 94 / 96 | 4.87% | 13.09% | 35.89% | 118.65 s | 0.0609 |
| Whisper Large-v3-turbo Q5_0 | 13.94% | 40.93% | 28.11% | 308 / 86 / 149 | 4.45% | 15.84% | 26.88% | 263.95 s | 0.1355 |
| GigaAM v3 RNNT | 4.90% | 12.03% | 8.64% | 89 / 49 / 29 | 2.54% | 29.34% | 14.53% | 94.64 s | 0.0486 |

GigaAM v3 RNNT had the lowest WER among the five tested recognizers,
whereas TinyASR had lower overall WER than these three Whisper configurations.
Whisper Large-v3-turbo was slightly better on quiet clips (13.94% vs 14.81%)
and had fewer deletions overall (86 vs 184); its higher insertion and
substitution counts contributed to its higher pooled WER. These model variants
are not an exhaustive comparison of Whisper or GigaAM.
TinyASR's noisy deletion rate was 14.99% (152 / 1,014), compared with 3.49%
quiet (32 / 918). Its file recognition was fast (48.34× realtime on this host,
including per-clip process startup), but a larger, more accurate Russian model
may be preferable for telephone audio. GigaAM model startup was 1.59 s once,
outside its summed elapsed total. Neither model's result on these segmented
clips determines accuracy on long continuous recordings.

Weight disk sizes: TinyASR 36.49 MiB + 2.10 MiB VAD; Whisper Tiny 74.09 MiB,
Small 181.28 MiB, Large-v3-turbo 547.45 MiB; GigaAM v3 425.71 MiB.
Disk footprint is not measured RAM consumption.

Machine-readable paired per-clip results (no transcripts or recordings):
[TinyASR](results/telephone/tinyasr-v0.2.0.json),
[Whisper Tiny](results/telephone/whisper-tiny-f16.json),
[Whisper Small](results/telephone/whisper-small-q5_1.json),
[Whisper Large-v3-turbo](results/telephone/whisper-large-v3-turbo-q5_0.json),
[GigaAM v3 RNNT](results/telephone/gigaam-v3-rnnt.json).

## Additional deletion diagnostic

TinyASR returned an empty normalized hypothesis for 7 of 90 noisy clips
(0/90 quiet); 10/90 noisy clips had at least half of their reference words
deleted (1/90 quiet). GigaAM v3 RNNT returned no empty normalized hypotheses
in either subset; 3/90 noisy and 0/90 quiet clips had at least half of their
words deleted. Whisper Tiny also returned no empty normalized hypotheses, but
had substantially more substitutions and insertions. A normalized empty
hypothesis includes outputs containing only removable tokens. This demonstrates
a concrete failure pattern worth tracing through VAD and decoding, not proven
VAD causation or a claim that full telephone calls will behave the same.

The publisher reports full-dataset baseline results for GigaAM v3 RNNT:
5.35% quietly and 18.09% noisily, and Whisper Large-v3-turbo 12.47% and
62.15% respectively. These are the publisher's scores on full subsets and
its own scoring/runtime; ours are independent measurements on the fixed
180-clip sample. Do not pool, rank across, or substitute those external
numbers for our paired measurements.
