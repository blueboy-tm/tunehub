# Android CPython JNI bridge (2.6.2c candidate)

The build-host script compiles `python_bridge.c` against the pinned Android
CPython headers and shared library using NDK r28c and API 24. It targets x86_64
and arm64-v8a, validates the CPython DT_NEEDED entry, the JNI export and the
16 KiB ELF LOAD alignment. Outputs are ignored under
`app/android/.generated/python/<abi>/bridge/`. Run after Python preparation:

```sh
bash packages/tunehub_ytdlp/scripts/build_android_python_bridge.sh
```

The fixed JNI entry point is `TuneHubPython.nativeSmoke(home: String): String`.
It initializes isolated CPython once, disables signal installation and bytecode
writes, and releases the GIL between calls. A process-wide mutex serializes
calls. Initialization failure is terminal until process restart. The smoke
report checks imports, SQLite, zlib, hashlib and the persistent call count.
It uses ASCII JSON for JNI transport. No arbitrary evaluation endpoint is
exposed. Python is not finalized when an Activity is destroyed.

This step builds the bridge only. Gradle asset/native library packaging,
private-storage extraction and Kotlin worker wiring are next. No Android
execution, TLS trust store, APK page alignment or real-device compatibility
is established by compilation alone. Re-run the bridge build after preparing
Python again, since preparation replaces the generated runtime tree.
