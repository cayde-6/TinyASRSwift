#!/usr/bin/env python3
"""Reproducible MTS AI RESON general-domain telephone ASR sample.

Downloads a deterministic subset, runs local CLIs, and exports only numerical
scores, opaque sample IDs / hashes and aggregate counts. No speech or text is
exported in the report. The local working directory contains source material.
"""
import argparse
import concurrent.futures
import hashlib
import json
import pathlib
import platform
import subprocess
import time
import urllib.request
import wave

from compare import distance, model_id, tokens

PIN = "21301635963415883d3868fd88b26d1df19881e9"
BASE = f"https://huggingface.co/datasets/MTSAIR/mws-reson-asr-osd/resolve/{PIN}"
SEED = "20261230"
CONDITIONS = ("general_quietly", "general_noisily")
P = pathlib.Path


def fetch(url):
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=90) as response:
                return response.read()
        except Exception:
            if attempt == 3:
                raise
            time.sleep(attempt + 1)


def sha(x):
    return hashlib.sha256(x).hexdigest()


def prepare(work, count):
    if count < 1:
        raise ValueError("count must be positive")
    work.mkdir(parents=True, exist_ok=True)
    fixtures = []
    metadata = {}
    for condition in CONDITIONS:
        data = fetch(f"{BASE}/{condition}/metadata.jsonl")
        rows = [json.loads(line) for line in data.splitlines() if line]
        metadata[condition] = dict(rows=len(rows), sha256=sha(data))
        if count > len(rows):
            raise ValueError(f"count exceeds available {condition} records")
        rows.sort(key=lambda r: sha(f"{SEED}:{condition}:{r['id']}".encode()))
        for row in rows[:count]:
            row = dict(row, condition=condition)
            row["key"] = sha(f"{condition}:{row['id']}".encode())[:20]
            fixtures.append(row)

    def convert(row):
        key = row["key"]
        original = work / f"{key}.8k.wav"
        wav = work / f"{key}.wav"
        data = fetch(f"{BASE}/{row['condition']}/{row['file_name']}")
        original.write_bytes(data)
        with wave.open(str(original)) as wf:
            assert (wf.getframerate(), wf.getnchannels(), wf.getsampwidth()) == (8000, 1, 2)
            duration = wf.getnframes() / wf.getframerate()
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(original),
                        "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", str(wav)],
                       check=True)
        with wave.open(str(wav)) as wf:
            assert (wf.getframerate(), wf.getnchannels(), wf.getsampwidth()) == (16000, 1, 2)
        original.unlink()
        row.update(audio_sha256=sha(data), pcm_sha256=sha(wav.read_bytes()), actual_seconds=duration)
        return row

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        fixtures = list(pool.map(convert, fixtures))
    (work / "manifest.json").write_text(json.dumps(dict(metadata=metadata, fixtures=fixtures), ensure_ascii=False, indent=2))
    print(f"Prepared {len(fixtures)} clips, {sum(r['actual_seconds'] for r in fixtures):.1f}s", flush=True)


def normalized(text):
    return [t for t in tokens(text) if t not in {"ээ", "аа", "мм"}]


def score(reference, hypothesis):
    r, h = normalized(reference), normalized(hypothesis)
    n, s, d, i = distance(r, h)
    return dict(words=len(r), errors=n, substitutions=s, deletions=d, insertions=i)


def summarize(records):
    results = {}
    for key in (*CONDITIONS, "all"):
        subset = [r for r in records if key == "all" or r["condition"] == key]
        summary = dict(clips=len(subset), seconds=sum(r["seconds"] for r in subset),
                       elapsed=sum(r["wall_seconds"] for r in subset))
        summary["rtf"] = summary["elapsed"] / summary["seconds"]
        for label in ("spoken", "written"):
            totals = {k: sum(r[label][k] for r in subset) for k in ("words", "errors", "substitutions", "deletions", "insertions")}
            totals.update(wer=totals["errors"]/totals["words"], deletion_rate=totals["deletions"]/totals["words"], deletion_share=totals["deletions"]/max(1,totals["errors"]))
            summary[label] = totals
        results[key] = summary
    return results


def run(args):
    manifest = json.loads((args.work / "manifest.json").read_text())
    fixtures = manifest["fixtures"]
    args.out.mkdir(parents=True, exist_ok=True)
    report = dict(dataset_revision=PIN, metadata=manifest["metadata"], seed=SEED,
                  host=platform.platform(), engine=args.engine, records=[])
    if args.engine == "tinyasr":
        report["models"] = [model_id(args.model), model_id(args.vad)]
    elif args.engine == "whisper":
        report["models"] = [model_id(args.model)]
    else:
        import torch
        import gigaam
        torch.backends.mkldnn.enabled = False
        torch.set_num_threads(4)
        torch.set_num_interop_threads(1)
        start = time.perf_counter()
        model = gigaam.load_model(args.gigaam_model, device="cpu", fp16_encoder=False, download_root=str(args.gigaam_cache))
        report["startup_seconds"] = time.perf_counter() - start
        report["gigaam_model"] = args.gigaam_model
        report["torch_version"] = torch.__version__
        report["models"] = [model_id(p) for p in sorted(args.gigaam_cache.glob(args.gigaam_model + "*")) if p.is_file()]
    partial = args.out / "partial.json"
    if partial.exists():
        saved = json.loads(partial.read_text())
        if (saved["dataset_revision"], saved["metadata"], saved["seed"], saved["engine"], saved["models"]) != (PIN, manifest["metadata"], SEED, args.engine, report["models"]):
            raise RuntimeError("Partial report is incompatible with this run")
        if args.engine == "gigaam":
            raise RuntimeError("For GigaAM, start a new output directory to measure a consistent single model load")
        report["records"] = saved["records"]
    completed = {r["key"]: r for r in report["records"]}
    for row in fixtures:
        key = row["key"]
        if key in completed:
            assert completed[key]["pcm_sha256"] == row["pcm_sha256"]
            continue
        wav = args.work / f"{key}.wav"
        start = time.perf_counter()
        if args.engine == "tinyasr":
            cmd = [str(args.cli), str(args.model), str(args.vad), "ru", str(wav)]
            p = subprocess.run(cmd, check=True, capture_output=True, text=True)
            hyp = p.stdout.strip()
        elif args.engine == "whisper":
            prefix = args.out / key
            cmd = [str(args.cli), "-m", str(args.model), "-l", "ru", "-t", "4", "-f", str(wav), "-otxt", "-of", str(prefix)]
            p = subprocess.run(cmd, check=True, capture_output=True)
            hyp = prefix.with_suffix(".txt").read_text(encoding="utf-8", errors="replace").strip()
            prefix.with_suffix(".txt").unlink()
        else:
            result = model.transcribe(str(wav))
            hyp = result["raw"].text if isinstance(result, dict) else result.text if hasattr(result, "text") else result
        elapsed = time.perf_counter() - start
        record = dict(key=key, condition=row["condition"], seconds=row["actual_seconds"], audio_sha256=row["audio_sha256"], pcm_sha256=row["pcm_sha256"],
                      wall_seconds=elapsed, spoken=score(row["text"], hyp), written=score(row["e2e_text"], hyp))
        report["records"].append(record)
        print(args.engine, key, record["spoken"]["errors"], elapsed, flush=True)
        (args.out / "partial.json").write_text(json.dumps(report, indent=2))
    report["summary"] = summarize(report["records"])
    (args.out / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    (args.out / "partial.json").unlink()
    print(json.dumps(report["summary"], indent=2), flush=True)


def main():
    p = argparse.ArgumentParser()
    sub = p.add_subparsers(dest="action", required=True)
    prep = sub.add_parser("prepare")
    prep.add_argument("work", type=P)
    prep.add_argument("--count", type=int, default=90)
    runner = sub.add_parser("run")
    runner.add_argument("work", type=P)
    runner.add_argument("out", type=P)
    runner.add_argument("--engine", choices=["tinyasr", "whisper", "gigaam"], required=True)
    runner.add_argument("--cli", type=P)
    runner.add_argument("--model", type=P)
    runner.add_argument("--vad", type=P)
    runner.add_argument("--gigaam-model", default="v3_rnnt")
    runner.add_argument("--gigaam-cache", type=P, default=P.home() / ".cache/gigaam")
    args = p.parse_args()
    if args.action == "prepare":
        prepare(args.work, args.count)
    else:
        run(args)


if __name__ == "__main__":
    main()
