#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
BASE=https://huggingface.co/TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models
PACK="${1:-en-ru-uk}"
case "$PACK" in
  *[!a-zA-Z0-9_-]*|"") echo "Invalid language pack name" >&2; exit 64 ;;
esac
mkdir -p Models
for file in "$PACK.tzf" silero_vad.onnx; do
  tmp=$(mktemp "Models/.${file}.XXXXXX")
  if curl -fsSL "$BASE/$file.gz" | gzip -dc > "$tmp"; then
    mv "$tmp" "Models/$file"
  else
    rm -f "$tmp"
    exit 1
  fi
done
