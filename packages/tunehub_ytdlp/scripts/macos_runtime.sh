#!/bin/sh
# Xcode build phase: install the verified runtime before the app is signed.
set -eu
package=$(cd "$PROJECT_DIR/../../packages/tunehub_ytdlp" && pwd)
app_dir=$(cd "$PROJECT_DIR/.." && pwd)
arm=0
intel=0
for arch in ${ARCHS:?Xcode ARCHS is required}; do
  case "$arch" in
    arm64) arm=1 ;;
    x86_64) intel=1 ;;
    *) echo "error: unsupported TuneHub macOS architecture: $arch" >&2; exit 1 ;;
  esac
done
case "$arm$intel" in
  10) target=macos-arm64 ;;
  01) target=macos-x64 ;;
  11) target=macos-universal ;;
  *) echo 'error: no supported macOS architecture' >&2; exit 1 ;;
esac
staging="$app_dir/build/tunehub-runtime/$target"
python3 "$package/scripts/prepare_runtime.py" --target "$target" --output "$staging"
# Preserve upstream signatures, including Deno's JIT entitlements. No --deep
# signing or lipo transformation. Local candidate; distribution signing TBD.
/usr/bin/codesign --verify --verbose=2 "$staging/yt-dlp/yt-dlp_macos"
for name in deno-arm64 deno-x64; do
  if [ -f "$staging/$name" ]; then
    /usr/bin/codesign --verify --verbose=2 "$staging/$name"
  fi
done
resources="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}"
destination="$resources/tunehub-runtime"
mkdir -p "$resources"
# Dedicated managed directory: don't merge in obsolete files.
if [ -L "$destination" ]; then
  echo 'error: unexpected runtime destination symlink' >&2
  exit 1
fi
rm -rf -- "$destination"
/usr/bin/ditto "$staging" "$destination"
