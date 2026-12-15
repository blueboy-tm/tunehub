# Phase 2.2.1 — QuickJS-NG evaluation (Linux)

> **Archived — historical evidence, not current implementation instructions.**
> See the [current architecture reference](../architecture/MEDIA-EXTRACTION.md) and
> [original revision](https://github.com/blueboy-tm/tunehub/blob/287a1a4d1910117f3c5ac5da88c5bf3b455d2ac8/docs/architecture/QUICKJS-EVALUATION.md).


The existing Deno release bundle stays unchanged. This development-only
benchmark downloads the official pinned QuickJS-NG 0.18.0 executable (x64 or
arm64) into a separate build directory, checks the release SHA-256, and runs
both engines against the same bundled yt-dlp. No application code, runtime
manifest, dependencies or default engine are changed. It is not a mobile
implementation or an end-user update mechanism.

From repository root, after building the phase 2 Linux release:

```sh
python3 -m unittest discover -s packages/tunehub_ytdlp/scripts -p 'test_*.py'
python3 packages/tunehub_ytdlp/scripts/evaluate_quickjs.py \
  --runtime-dir app/build/linux/x64/release/bundle/runtime \
  --output app/build/tunehub-quickjs-evaluation \
  --url 'https://music.youtube.com/watch?v=qyP_Vi_DHIQ' --rounds 3
```

Use the `arm64` bundle path on ARM64 Linux. For a control, run the same
command with an authorized SoundCloud URL and `--rounds 1`. That does not
exercise EJS. Python and optional GNU `/usr/bin/time` are developer tools,
not new app dependencies. The first evaluation needs network access to the
pinned GitHub release; media extraction needs provider access as usual.

The benchmark alternates engine order, disables the yt-dlp disk cache,
config files, remote EJS, plugins, self-updates and other JS runtimes,
uses a private temporary directory and no system PATH lookup for engines.
Only non-sensitive format signatures, timings, warning categories and
solver evidence are reported; raw stdout/stderr remain in memory. The test
assumes trusted local build files, public authorized media and ordinary
provider access. It is not an OS sandbox. Avoid concurrent runs sharing
one evaluation output directory. Temporary directories can survive an
abrupt host/process termination. Build outputs must stay out of Git.

A round matches when both engines extract the same media ID and identical
multisets of format IDs, protocols, containers, codecs, resolution, FPS,
language, channels, dynamic range and DRM flag. Signed URLs, expiring
parameters, bitrates and file sizes are not equality criteria. Storyboards
are excluded as in the app. On YouTube the test additionally requires a
solver execution log and bundled EJS log for each run. RSS (if GNU time is
available) is a peak resident-set measurement, not aggregate process-tree
RAM; end-to-end elapsed time includes network variability, not just JS CPU.
Exit 0: all rounds match; 1: differences or failed runs; 2: setup error.
Live format availability may fluctuate; differences are not automatically
an engine defect. Test more representative authorized media before adoption.

QuickJS's smaller binary and embeddability are promising, but CLI success
does not prove mobile support, sandbox equivalence, or in-process EJS
compatibility. Upstream prefers Deno and documents QuickJS temporary-file
execution risks. Review the permission model and mobile bridge separately.
Keep Deno as the production baseline until the evaluation is reviewed.

Sources:
- https://github.com/yt-dlp/yt-dlp/wiki/EJS
- https://github.com/quickjs-ng/quickjs/releases/tag/v0.18.0
- https://api.github.com/repos/quickjs-ng/quickjs/releases/tags/v0.18.0
