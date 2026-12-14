# Android EJS smoke

See [Android V8 runtime](ANDROID-V8-RUNTIME.md) for preparation, the fixed
`ejsSmoke` debug method and native compatibility gates. The EJS wheel remains
pinned and verified; the Android adapter now uses its own V8 provider. Run the
offline V8 smoke and real YouTube Music EJS smoke using
`app/tool/android_python_smoke.dart`. Require matching versions, positive
solver/audio counts and zero JS errors. No FFmpeg executable is required.
