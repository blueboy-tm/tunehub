#!/bin/bash
# Invoked by Runner before Embed Frameworks and final app signing.
set -e
cd "$PROJECT_DIR"
RUNTIME="$PROJECT_DIR/../../packages/tunehub_ytdlp"
PIN="$RUNTIME/scripts/read_runtime_pin.py"
YTDLP_VERSION="$(python3 -B "$PIN" yt_dlp_version)"
EJS_VERSION="$(python3 -B "$PIN" ejs_version)"
PYTHON_VERSION="$(python3 -B "$PIN" mobile python_version)"
STDLIB="$CODESIGNING_FOLDER_PATH/python/lib/python${PYTHON_VERSION%.*}"
QUICKJS_VERSION="$(python3 -B "$PIN" mobile quickjs_version)"
EJS_METADATA="yt_dlp_ejs-$EJS_VERSION.dist-info"
XC=.generated/Python.xcframework
if [ ! -f "$XC/build/utils.sh" ]; then
  echo 'error: Run packages/tunehub_ytdlp/scripts/prepare_ios_python.sh from the repository root first.' >&2
  exit 1
fi
case "$EFFECTIVE_PLATFORM_NAME" in
  -iphoneos|-iphonesimulator) ;;
  *) echo 'error: Unsupported Python iOS build platform' >&2; exit 1;;
esac
# The shared stdlib needs exactly one architecture-specific overlay.
if [ "$ARCHS" != arm64 ] && [ "$ARCHS" != x86_64 ]; then
  echo "error: Embedded Python needs a single architecture (ARCHS=$ARCHS)" >&2
  exit 1
fi
if [ "$(awk '/^Python version:/ { print $3 }' .generated/python-VERSIONS)" != "$PYTHON_VERSION" ]; then
  echo 'error: Prepared iOS Python does not match runtime.lock.json. Run prepare_ios_python.sh again.' >&2
  exit 1
fi
if [ "$(awk '
  $2 == "QJS_VERSION_MAJOR" { major = $3 }
  $2 == "QJS_VERSION_MINOR" { minor = $3 }
  $2 == "QJS_VERSION_PATCH" { patch = $3 }
  END { print major "." minor "." patch }
' .generated/quickjs/include/quickjs.h)" != "$QUICKJS_VERSION" ]; then
  echo 'error: Prepared iOS QuickJS does not match runtime.lock.json. Run prepare_ios_quickjs.sh again.' >&2
  exit 1
fi
# Upstream helper signs each extension. An unsigned device build has no
# signing identity; sign its nested frameworks ad hoc for this local artifact.
# Real signed builds retain the identity supplied by Xcode.
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
source "$XC/build/utils.sh"
install_python "$XC"
# Trim only development/test packages in the staged app, never the XCFramework.
/bin/bash "$PROJECT_DIR/../../packages/tunehub_ytdlp/scripts/trim_ios_python.sh" \
  "$STDLIB"
# Install only pinned pure-Python source. All code is bundled before signing.
YTDLP=.generated/yt-dlp
if [ ! -f "$YTDLP/yt_dlp/version.py" ]; then
  echo 'error: Run packages/tunehub_ytdlp/scripts/prepare_ios_ytdlp.sh first.' >&2
  exit 1
fi
if ! grep -Fxq "__version__ = '$YTDLP_VERSION'" "$YTDLP/yt_dlp/version.py"; then
  echo 'error: Prepared iOS yt-dlp does not match runtime.lock.json. Run prepare_ios_ytdlp.sh again.' >&2
  exit 1
fi
SITE="$STDLIB/site-packages"
mkdir -p "$SITE/yt_dlp" "$SITE/tunehub_ytdlp_licenses"
rsync -a --delete --exclude '__pycache__' "$YTDLP/yt_dlp/" "$SITE/yt_dlp/"
cp "$YTDLP/LICENSE" "$SITE/tunehub_ytdlp_licenses/"
if [ -f "$YTDLP/THIRD_PARTY_LICENSES.txt" ]; then
  cp "$YTDLP/THIRD_PARTY_LICENSES.txt" "$SITE/tunehub_ytdlp_licenses/"
fi
cp "$PROJECT_DIR/../../packages/tunehub_ytdlp/ios/soundcloud_smoke.py" "$SITE/tunehub_soundcloud_smoke.py"
# Static QuickJS is linked into Runner; preserve its upstream license in the app.
cp "$PROJECT_DIR/../../packages/tunehub_ytdlp/ios/QUICKJS-LICENSE.txt" "$SITE/tunehub_ytdlp_licenses/"
cp "$PROJECT_DIR/../../packages/tunehub_ytdlp/ios/quickjs_smoke.py" "$SITE/tunehub_quickjs_smoke.py"
# Pure-Python EJS wheel (including dist-info and license metadata).
EJS=.generated/ejs
if ! grep -Fxq "Version: $EJS_VERSION" "$EJS/$EJS_METADATA/METADATA"; then
  echo 'error: Prepared iOS EJS is missing or does not match runtime.lock.json. Run prepare_ios_ejs.sh again.' >&2
  exit 1
fi
mkdir -p "$SITE/yt_dlp_ejs" "$SITE/$EJS_METADATA"
rsync -a --delete --exclude '__pycache__' "$EJS/yt_dlp_ejs/" "$SITE/yt_dlp_ejs/"
rsync -a --delete "$EJS/$EJS_METADATA/" "$SITE/$EJS_METADATA/"
cp "$RUNTIME/lib/runtime.lock.json" "$SITE/tunehub_runtime.lock.json"
cp "$PROJECT_DIR/../../packages/tunehub_ytdlp/ios/ejs_smoke.py" "$SITE/tunehub_ejs_smoke.py"
cp "$PROJECT_DIR/../../packages/tunehub_ytdlp/ios/embedded_extract.py" "$SITE/tunehub_embedded_extract.py"
