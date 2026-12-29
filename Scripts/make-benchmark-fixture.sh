#!/usr/bin/env bash
# Generate non-private synthetic English speech locally (no model accuracy claim).
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:-.build/benchmark/english.wav}"
mkdir -p "$(dirname "$output")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
/usr/bin/say -v Samantha -r 155 -o "$tmp/english.aiff" -f Benchmarks/English.txt
/usr/bin/afconvert -f WAVE -d LEI16@16000 -c 1 "$tmp/english.aiff" "$tmp/english.wav"
mv "$tmp/english.wav" "$output"
echo "Fixture: $output"
shasum -a 256 "$output"
