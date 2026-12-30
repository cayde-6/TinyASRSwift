# Dataset attribution and licenses

The Russian FLEURS reference excerpts in `results/matched-beam4.json` and
`results/whisper-default.json` originate from:

* **FLEURS: Few-shot Learning Evaluation of Universal Representations of Speech**,
  Alexis Conneau et al., Google Research and FLEURS contributors (2022).
* [Dataset](https://huggingface.co/datasets/google/fleurs), Russian `ru_ru`
  test partition at revision
  [8d6448449ef85cacf10301f85c215be519e08061](https://huggingface.co/datasets/google/fleurs/tree/8d6448449ef85cacf10301f85c215be519e08061).
* [Paper](https://arxiv.org/abs/2205.12446).
* Dataset license: [Creative Commons Attribution 4.0 International (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/).

The source reference text remains under CC BY 4.0; the Apache-2.0 repository
license does not relicense these excerpts. We selected test records, converted
the audio to mono 16 kHz WAV and assembled one longer input with silence
between clips. The result files include corresponding reference text,
model-generated hypotheses, scoring and timing observations. No FLEURS speech
recordings, source parquet files, synthesized voice audio, or model weights
are distributed here. The experiment scripts and invented stress-test text
are provided under the repository's Apache-2.0 license. All synthetic
examples are fictional and do not describe actual events.

Whisper is an OpenAI model, executed locally with the independently distributed
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) implementation; neither
its implementation nor its weights are copied into this directory. The TinyASR
runtime/model notices remain in the repository's existing NOTICE and upstream
licenses. No claim of affiliation with, or endorsement by, FLEURS, OpenAI,
whisper.cpp or Telegram is made.
