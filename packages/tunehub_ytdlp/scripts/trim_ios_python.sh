#!/bin/bash
# First-pass size optimization. No extractor, native framework or TLS pruning.
set -euo pipefail
if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo 'usage: trim_ios_python.sh <staged python/lib/python3.14>' >&2
  exit 1
fi
stdlib=$1
case "$stdlib" in
  */python/lib/python3.14) ;;
  *) echo 'error: expected staged Python standard library path' >&2; exit 1;;
esac
if [ ! -f "$stdlib/encodings/__init__.py" ] || [ ! -d "$stdlib/lib-dynload" ] || [ -L "$stdlib" ]; then
  echo 'error: staged Python standard library is missing or unexpected' >&2
  exit 1
fi
before=$(du -sk "$stdlib" | awk '{print $1}')
# CPython's own regression suite, desktop IDE/demo and offline pip bootstrap
# are not needed by this metadata-only application. Keep every other module.
for name in test idlelib turtledemo ensurepip; do
  rm -rf -- "$stdlib/$name"
done
after=$(du -sk "$stdlib" | awk '{print $1}')
printf 'TuneHub iOS stdlib trim: %s -> %s KiB (saved %s KiB allocated)\n' \
  "$before" "$after" "$((before - after))"
