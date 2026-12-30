#!/usr/bin/env python3
"""Paired local TinyASR context diagnostic on the six synthetic mixed-speech fixtures."""
import argparse
import hashlib
import json
import pathlib
import platform
import subprocess
import tempfile
import time
import wave

from compare import model_id, scores
from diagnostics import hit

P = pathlib.Path
UNRELATED_GLOSSARY = [
    "Swift Package Manager", "Ktor", "CocoaPods", "Dart", "Flutter",
    "React Native", "Firebase", "Fastlane", "Jenkins", "Docker",
    "Kubernetes", "GraphQL", "Redis", "PostgreSQL", "OAuth", "WebSocket",
    "Figma", "Vapor", "Realm", "CoreData", "Sentry", "RxJava",
]

def prepare_audio(fixtures, records):
    fixtures.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        for record in records:
            dest = fixtures / (record["id"] + ".wav")
            if dest.exists():
                raise FileExistsError(f"Refusing to overwrite {dest}")
            source = P(tmp) / (record["id"] + ".aiff")
            subprocess.run([
                "say", "-v", "Milena", "-r", "155", "-o", str(source),
                record["reference"],
            ], check=True)
            subprocess.run([
                "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error",
                "-i", str(source), "-ar", "16000", "-ac", "1", "-c:a",
                "pcm_s16le", str(dest),
            ], check=True)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=P)
    parser.add_argument("out", type=P)
    parser.add_argument("--cli", type=P, required=True)
    parser.add_argument("--model", type=P, required=True)
    parser.add_argument("--vad", type=P, required=True)
    parser.add_argument("--generate", action="store_true", help="Create six local Milena TTS WAVs in a fresh directory")
    parser.add_argument("--explicit-comparison", action="store_true", help="Include v0.3.0 explicit phrase API configurations")
    args = parser.parse_args()
    here = P(__file__).parent
    records = [r for r in json.loads((here / "stress.json").read_text()) if r["category"] == "code_switch"]
    if args.generate:
        prepare_audio(args.fixtures, records)
    known = [term for row in records for term in row["targets"]]
    previous = json.loads((here / "results" / "matched-beam4.json").read_text())["engines"]["tinyasr"]["records"]
    previous_hashes = {r["id"]: r["sha256"] for r in previous}
    for record in records:
        audio = args.fixtures / (record["id"] + ".wav")
        record["sha256"] = hashlib.sha256(audio.read_bytes()).hexdigest()
        with wave.open(str(audio)) as data:
            assert (data.getframerate(), data.getnchannels(), data.getsampwidth()) == (16000, 1, 2)
            record["duration"] = data.getnframes() / data.getframerate()
    output = {
        "configuration": {
            "synthetic_voice": "macOS Milena, 155 words/minute",
            "host": platform.platform(),
            "processor": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "model": model_id(args.model), "vad": model_id(args.vad),
            "language": "ru", "threads": 4, "beam_width": 4,
            "same_wavs_in_all_configurations": True,
            "matches_original_comparison_audio": all(r["sha256"] == previous_hashes.get(r["id"]) for r in records),
            "known_glossary": known, "unrelated_glossary": UNRELATED_GLOSSARY,
            "note": "Known glossary contains the intended target terms; all clips receive the same glossary, not one personalized to each clip. Diagnostic, not blinded evaluation. Score 3 is exploratory, not a recommended universal score.",
        },
        "runs": {},
    }
    with tempfile.TemporaryDirectory() as work:
        known_file, other_file = P(work) / "known.txt", P(work) / "unrelated.txt"
        known_file.write_text("\n".join(known) + "\n")
        other_file.write_text("\n".join(UNRELATED_GLOSSARY) + "\n")
        runs = [
            ("no_context", [], None),
            ("known_default", ["--hotwords", str(known_file)], None),
            ("known_score3", ["--hotwords", str(known_file), "--context-score", "3"], 3),
            ("unrelated_score3", ["--hotwords", str(other_file), "--context-score", "3"], 3),
        ]
        if args.explicit_comparison:
            runs.extend([
                ("explicit_default", ["--phrases", str(known_file)], None),
                ("explicit_score3", ["--phrases", str(known_file), "--context-score", "3"], 3),
                ("explicit_unrelated_score3", ["--phrases", str(other_file), "--context-score", "3"], 3),
            ])
        for name, extra, score in runs:
            rows = []
            for record in records:
                audio = args.fixtures / (record["id"] + ".wav")
                start = time.perf_counter()
                hypothesis = subprocess.check_output([
                    str(args.cli), str(args.model), str(args.vad), "ru", str(audio), *extra
                ], text=True).strip()
                elapsed = time.perf_counter() - start
                rows.append({
                    **record, "hypothesis": hypothesis,
                    "target_hits": [term for term in record["targets"] if hit(term, hypothesis)],
                    "unrelated_glossary_hits": [term for term in UNRELATED_GLOSSARY if hit(term, hypothesis)],
                    "wall_seconds": elapsed,
                    **scores(record["reference"], hypothesis),
                })
            total_words = sum(r["ref_words"] for r in rows)
            word_errors = sum(r["word_errors"] for r in rows)
            total_chars = sum(r["ref_chars"] for r in rows)
            char_errors = sum(r["char_errors"] for r in rows)
            summary = {
                "clips": len(rows), "target_hits": sum(len(r["target_hits"]) for r in rows),
                "target_total": sum(len(r["targets"]) for r in rows),
                "unrelated_glossary_hits": sum(len(r["unrelated_glossary_hits"]) for r in rows),
                "word_errors": word_errors, "reference_words": total_words, "wer": word_errors / total_words,
                "char_errors": char_errors, "reference_chars": total_chars, "cer": char_errors / total_chars,
            }
            output["runs"][name] = {"explicit_score": score, "summary": summary, "records": rows}
            print(name, json.dumps(summary))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n")

if __name__ == "__main__":
    main()
