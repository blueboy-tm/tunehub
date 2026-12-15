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

Scope: continuing an already playing audio track when pressing Home,
switching apps or locking the screen, plus play/pause/seek/stop controls.
Goal 6.8 candidate explicitly disables the Video widget's automatic background
pause and foreground resume. On mobile hidden/paused lifecycle events the
existing serialized playback controller requests mpv vid=no; resumed requests
vid=auto, without calling play/pause or changing the logical session. This is
best-effort and must be verified on real Release devices (including separate
video/audio streams); suppressing decode does not guarantee lower network
usage or native resource cost. No PiP, next/previous queue or automatic
playback after process death.
Android task-removal survival depends on OS/OEM behavior. Force stop and
iOS force quit are not supported.

## Validation on physical devices

From app, resolve packages with flutter pub get, review and commit the
generated pubspec.lock and any required platform plugin registration changes.
Run flutter analyze and flutter test test/playback_test.dart
test/playback_quality_test.dart. Then install Release on each device.

- Start YM/Y/SC audio and confirm audible output; Home and lock for 60+ seconds.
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
