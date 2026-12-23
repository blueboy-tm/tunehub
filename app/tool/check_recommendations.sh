#!/usr/bin/env bash
# Local regression and optional public provider diagnostics; no account/key.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mode="${1:-}"
case "$mode" in
  ''|--live|--live-only) ;;
  *) printf 'Usage: %s [--live | --live-only]\n' "$0" >&2; exit 2 ;;
esac
cd "$root"
if [[ "$mode" != --live-only ]]; then
  printf '\n=== Offline recommendation contracts (Dart) ===\n'
  dart test test/keyless_recommendations_test.dart test/ym_radio_test.dart test/public_charts_test.dart --reporter expanded
  printf '\n=== Offline queue and personalized Home (Flutter) ===\n'
  (
    cd app
    flutter test --no-pub --reporter expanded test/autoplay_test.dart test/related_tracks_test.dart test/for_you_test.dart test/home_feed_test.dart test/recommendations_page_test.dart test/library_context_widget_test.dart test/widget_test.dart
  )
fi
if [[ "$mode" == --live || "$mode" == --live-only ]]; then
  printf '\n=== Live public provider diagnostics ===\n'
  TUNEHUB_LIVE_RECOMMENDATIONS=1 dart test test/live_recommendation_contract_test.dart --reporter expanded
fi
