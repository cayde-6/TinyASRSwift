#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
UPSTREAM_REV=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
UP="$ROOT/.build/upstream"
OUT="$ROOT/.build/native"
DEST="$ROOT/Vendor/CTinyASR.xcframework"
export PATH="$HOME/.cargo/bin:$PATH"
export RUSTUP_TOOLCHAIN=1.101.0
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal
export IPHONEOS_DEPLOYMENT_TARGET=15.0 MACOSX_DEPLOYMENT_TARGET=12.0
mkdir -p "$OUT" "$ROOT/Vendor"
if [[ ! -d "$UP/.git" ]]; then
  git clone --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr.git "$UP"
  git -C "$UP" sparse-checkout init --cone
  git -C "$UP" sparse-checkout set src include
fi
if ! git -C "$UP" cat-file -e "$UPSTREAM_REV^{commit}" 2>/dev/null; then
  git -C "$UP" fetch --depth 1 origin "$UPSTREAM_REV"
fi
git -C "$UP" checkout --detach "$UPSTREAM_REV"
PATCH="$ROOT/ThirdParty/TinyASR/explicit-context-phrases.patch"
if git -C "$UP" apply --check "$PATCH"; then
  git -C "$UP" apply "$PATCH"
elif ! git -C "$UP" apply --reverse --check "$PATCH"; then
  echo "Native source does not match pinned patch" >&2
  exit 1
fi
for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin; do
  rustup target add "$target"
  CARGO_TARGET_DIR="$OUT/target" cargo build --manifest-path "$UP/Cargo.toml" --release --features c-api --target "$target"
done
mkdir -p "$OUT/headers"
cp "$UP/include/"*.h "$OUT/headers/"
cat > "$OUT/headers/module.modulemap" <<'MAP'
module CTinyASR {
    header "tinyasr.h"
    header "tinylid.h"
    export *
}
MAP
lipo -create "$OUT/target/aarch64-apple-ios-sim/release/libtinyasr.a" "$OUT/target/x86_64-apple-ios/release/libtinyasr.a" -output "$OUT/libtinyasr-sim.a"
lipo -create "$OUT/target/aarch64-apple-darwin/release/libtinyasr.a" "$OUT/target/x86_64-apple-darwin/release/libtinyasr.a" -output "$OUT/libtinyasr-mac.a"
# Generate into a staging directory so a failed compilation won't destroy a working artifact.
rm -rf "$OUT/CTinyASR.xcframework"
xcodebuild -create-xcframework \
  -library "$OUT/target/aarch64-apple-ios/release/libtinyasr.a" -headers "$OUT/headers" \
  -library "$OUT/libtinyasr-sim.a" -headers "$OUT/headers" \
  -library "$OUT/libtinyasr-mac.a" -headers "$OUT/headers" \
  -output "$OUT/CTinyASR.xcframework"
rm -rf "$DEST"
mv "$OUT/CTinyASR.xcframework" "$DEST"
