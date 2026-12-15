# Phase 2.7.4C — Automatic desktop engine updates

Current app eligibility is documented in [Engine updates](ENGINE-UPDATES.md).
The sandboxed macOS app performs informational checks and receives engine
changes in signed app builds.

Eligible desktop installations default to automatic updates when no engine
update preference has been saved. Eligibility requires a desktop build with
a usable TuneHub release public key. The existing `engine_updates` record
keeps its key and schema. Saved on/off choices and intervals still take
precedence. The default interval is 24 hours, with the existing 6-hour to
7-day settings range. Builds with the repository's empty key configuration
keep the previous informational check behavior.

## Schedule, retries and rollback

The app's existing Settings controller runs the startup check and subsequent
checks on its existing in-session timer. In eligible builds, the timer also
checks the dedicated TuneHub release for the latest compatible signed offer.
The upstream yt-dlp check remains informational and can finish independently.
The automatic path uses the [same downloader](DESKTOP-RUNTIME-DOWNLOADER.md)
as the manual path. Signed metadata is verified before the archive request,
and the archive and extracted runtime are verified before the
[store](DESKTOP-SIGNED-RUNTIME.md) can publish them. The runtime inventory
refreshes after activation. Android and iOS retain their existing update paths.

A cycle has one initial attempt and up to three retries, with delays of 5
seconds, 30 seconds and 2 minutes. Busy leases, transient connection or server
failures, and timeouts may retry. Signature, archive, compatibility, TLS and
other permanent failures end the cycle. Rate-limit responses and HTTP
responses carrying `Retry-After` receive no immediate retry. A busy
activation retains the verified stage across retries, so the next attempt
rechecks trust and sequence and reuses the payload. At exhaustion the
downloader discards the stage and waits for the regular check interval.

Settings still supports manual check, install, cancellation and rollback.
Turning off automatic updates cancels automatic transfers and queued retries
without cancelling a manually started operation. Cancellation can interrupt
metadata transfer, archive transfer, verification or a retry delay. Once
publication has entered the store transaction, that transaction settles under
the runtime lease. Manual rollback stops the desktop worker and clears its
deferred stage before rolling back. The signed high-water mark stays in the
activation journal, so a later check cannot reinstall the rolled-back
release. Verified staging lasts for the session, and interrupted stages are
handled by the downloader's existing next-session cleanup.

## Runtime retention

After a successful install or rollback, the store prunes obsolete versions
under the existing exclusive runtime lease. It retains the active and
previous selections from every retained journal generation, including the
recovery generation. A damaged or ambiguous journal cannot authorize
deletion. Cleanup failure leaves published activation intact.

The store marks newly managed directories before publishing them. Cleanup
only considers those marked directories, leaving earlier installations and
unrelated files alone. Managed extraction also pins its runtime on disk
before handing it to the child process. The pin is removed when the
execution callback completes. A pin left after process interruption is kept
conservatively because an orphaned child may still need that directory.
Pruning stays inside the runtime store and does not follow symbolic links.
[Dart recursive directory deletion behavior](https://api.dart.dev/dart-io/Directory/delete.html)

## Verification

| Check | Result |
| --- | --- |
| Core Dart | Scoped analysis passed. 164 tests passed. |
| Extraction package | Scoped analysis passed. 11 store tests passed, including pruning, retained recovery paths and execution pins. |
| Flutter app | Analysis passed. 189 tests passed and one was skipped. The total includes the 17 downloader fixtures. |
| macOS ARM64 automatic-update fixture | All 17 downloader fixtures passed. A local HTTPS release using temporary signing keys triggered an automatic install without a Settings action. The fixture returned a transient server failure, held an extraction lease through the next download, and then verified activation without redownloading. The existing native desktop extraction backend ran the successor and rollback restored the bundle. Additional cases covered bounded retries, integrity failures, rate limiting, opt-out and rollback during transfer. |
| Clean macOS release build | Built a universal x86_64/arm64 app in an isolated checkout. The local ad-hoc signature passed deep, strict verification. |
| Relevant host Python | 17 modular package, 11 runtime preparation and four macOS preparation tests passed. |
| Linux, Windows and Intel macOS native verification | **NOT RUN**. The host was Apple Silicon macOS. |
| Developer ID, notarization and published production feed | **NOT RUN**. This phase used temporary fixture keys and a local HTTPS release. |

Before distribution, run native Linux and Windows checks for both supported
architectures and native Intel macOS checks, including extraction, interrupted
transfers, lease contention, cleanup and rollback. Verify Developer ID signing
and notarization with a quarantined production payload inside the macOS app
sandbox. Production keys and publishing remain separate.
