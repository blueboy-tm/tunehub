# Mobile background audio

The existing Riverpod PlaybackController owns media_kit and its private
HTTP relay. audio_service exposes that same session to Android's
mediaPlayback foreground service and iOS Now Playing/remote commands.
No second player, new extractor, persistent stream URLs or runtime
download path is introduced. Android uses the shared AudioServiceActivity
Flutter engine, with the existing private :extraction service unchanged.
iOS enables only the audio background mode.

The audio_session music configuration is activated before opening playback
and before resuming a paused track. Interruption/headphone removal pauses
(or cancels an in-progress open/quality switch); no automatic resume.
Stop, failure and completion remove the system media session. A paused
Android session may retain its foreground notification for remote resume;
task removal while paused stops it. System metadata contains display title,
artist, duration, a local opaque ID and a validated local artwork file URI,
not provider URLs or credentials. Artwork uses existing provider-policy-aware
selection and cache, with bounded attempts; it loads independently of audio.
Track changes, stop and provider-policy changes invalidate late artwork.
Native notification artwork is downscaled to 512 pixels where supported.
On Android, an explicit play of a selected source publishes play intent
with a loading state as soon as extraction starts. This lets Android
promote the media service while the activity is still in the foreground.
Pause and stop cancel an unfinished open.

On iOS, natural queue handoff requests a bounded UIKit background task
and preserves the active audio session while preparing the next item. The
window ends on playback readiness, cancellation, exhaustion or expiration.
No silent audio is used. The current implementation also includes a best-effort
bounded startup assertion for an initial selected source, through
`playback_startup_protection.dart` and `AppDelegate.swift`. Attempt IDs prevent
stale completion from releasing or expiring a newer assertion. iOS may still
suspend an unfinished extraction; immediate Play + lock must be revalidated
on physical release devices. Earlier iPhone 11 experiments reproduced the
timeout; they are historical evidence, not the current implementation.

Scope: continuing an already playing audio track when pressing Home,
switching apps or locking the screen, plus play/pause/seek/stop controls.
Goal 6.8 candidate explicitly disables the Video widget's automatic background
pause and foreground resume. On mobile hidden/paused lifecycle events the
existing serialized playback controller requests mpv vid=no; resumed requests
vid=auto, without calling play/pause or changing the logical session. This is
best-effort and must be verified on real Release devices (including separate
video/audio streams); suppressing decode does not guarantee lower network
usage or native resource cost. The in-app queue is implemented; the system
handler currently exposes play/pause/seek/stop, not native next/previous
commands. No PiP or automatic playback after process death.
Android task-removal survival depends on OS/OEM behavior. Force stop and
iOS force quit are not supported.

## Validation on physical devices

From app, resolve packages with flutter pub get, review and commit the
generated pubspec.lock and any required platform plugin registration changes.
Run flutter analyze and flutter test test/playback_test.dart
test/playback_quality_test.dart. Then install Release on each device.

- Start YM/Y/SC audio and confirm audible output; Home and lock for 60+ seconds.
- On an iPhone Release build, lock once audio is audible and let a playlist
  cross two track boundaries. Confirm cancellation and session cleanup on Stop
  and on exhaustion. Repeat with YouTube/YouTube Music and SoundCloud. A related
  Release build passed next-track handoff on iPhone 11; the current candidate
  still needs its own physical smoke test. Also test immediate lock during
  cold extraction as a separate scenario.
- On Android, press Home while a selected source is still being prepared.
  Verify the foreground service stays active and audio starts when ready.
- Confirm playback position advances and returning to app uses the same track.
- Use lock-screen/notification play/pause/seek/stop. Stop and end-of-track
  must remove the active notification; no new extraction on resume.
- Check headset removal, phone call, competing audio app, Bluetooth, Android
  recents swipe and pause/resume with screen locked. No unexpected auto resume.
- Repeat Android extraction isolation and audio/video quality-switch smoke;
  validate iOS audio session category with actual libmpv. Test no duplicate
  Flutter engines/players on Activity recreation. Test desktop builds unchanged.
- Android 14+ foreground service permissions and Android 15+ audio-focus
  restrictions require device verification; battery policies can still stop apps.

The dependency lockfile and Apple plugin configuration are committed (6b59a88, 6f2ea80). The owner's Flutter suite passed 238 tests with 2 skipped before the final build configuration commit. Post-artwork physical lock-screen/notification checks and a clean native build with the new plugins remain verification items. [Goal 6.8](../goals/06/6.8-quality-video.md) explicitly requires audible background playback in Video mode; do not claim the current baseline already guarantees it.

## Android Release notification diagnosis

The notification icon and the three audio_service transport drawables are
explicitly retained by `res/raw/keep_playback_resources.xml`. The plugin
looks these up by name. On API 33+ Stop is a MediaSession custom action and
requires a valid drawable ID. The upstream plugin normally preserves its
standard icons, but explicit keep rules guard against shrinker changes.
This is a defensive correction, not a verified diagnosis of a specific APK.
No new notification permission prompt is added: Android's media-session
notifications are exempt from Android 13's runtime notification permission.
Device notification channel and lock-screen settings still matter.

On a connected Android phone, start an actual track in the Release app and run:

```sh
adb logcat -d -s flutter | grep TuneHubMedia
adb shell dumpsys media_session | grep -A 20 -B 3 dev.tunehub.app
adb shell dumpsys activity services dev.tunehub.app
```

The first command prints only initialization/publication categories and
processing/playing transitions. Review the other outputs locally; share only
sanitized service/session state (no track metadata, URLs or tokens). A healthy
active session should have a foreground mediaPlayback service and a playing
media session. Verify notification shade, quick settings and lock screen;
check the TuneHub playback notification channel and lock-screen settings if
native state exists but the UI does not show it. Stop should remove the card.

Added offline assertions for the resource keep rules and error classification.
No Flutter SDK, built APK or physical Android device was available to the
editor; analysis, tests and actual Release notification visibility remain
unverified. Do not mark the native background-audio gate complete yet.
