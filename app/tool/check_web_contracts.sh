#!/usr/bin/env bash
# Offline scraper/normalization regressions and explicit public live checks.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"
case "${1:-}" in
  '')
    printf '\n=== Offline web contracts and catalog parsing ===\n'
    dart test test/web_provider_resilience_test.dart test/goal3_provider_test.dart test/search_test.dart test/detail_test.dart test/youtube_page_test.dart test/ym_catalog_coverage_test.dart test/ym_discography_contract_test.dart test/spotify_tracklist_test.dart test/catalog_paging_test.dart test/artwork_test.dart --reporter expanded
    printf '\n=== Offline media extraction and playback integration ===\n'
    ( cd app && flutter test --no-pub --reporter expanded test/media_extraction_test.dart test/playback_diagnostics_test.dart test/playback_http_session_test.dart test/playback_quality_test.dart test/playback_source_switch_test.dart )
    printf '\n=== Offline recommendation consumers ===\n'
    bash app/tool/check_recommendations.sh
    ;;
  --live-discovery)
    TUNEHUB_LIVE_PROVIDERS=1 dart test test/live_discovery_contract_test.dart --reporter expanded
    ;;
  --live-extraction)
    (cd app && TUNEHUB_LIVE_EXTRACTION=1 flutter test --no-pub --reporter expanded test/live_media_extraction_contract_test.dart)
    ;;
  --live-recommendations)
    bash app/tool/check_recommendations.sh --live-only
    ;;
  *)
    printf 'Usage: %s [--live-discovery | --live-extraction | --live-recommendations]\n' "$0" >&2
    exit 2
    ;;
esac
