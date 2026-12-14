# iOS EJS smoke

See [iOS JavaScriptCore runtime](IOS-JSC-RUNTIME.md) for the current debug-only
migration, preparation commands and fixed EJS fixture. CPython and EJS remain
bundled before signing; no runtime code downloads are introduced. The smoke
uses the scoped JSC provider and reports finite evaluation outcomes, not a
hard deadline or heap-cap guarantee.
