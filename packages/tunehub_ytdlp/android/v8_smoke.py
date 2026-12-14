"""Fixed offline Android CPython -> V8 checks; no arbitrary UI input."""
def run():
    import _tunehub_v8 as native
    def rejected(source, timeout=2000):
        try:
            native.eval(source, timeout)
        except (ValueError, RuntimeError):
            return True
        return False
    def interrupted():
        try:
            native.eval('while (true) {}', 100)
        except TimeoutError:
            return True
        return False
    checks = {
        'builtin': native.version() == '6.0.2',
        'eval': native.eval('String(6 * 7)') == '42',
        'unicode': native.eval("'\u2603'") == '\u2603',
        'exception': rejected("throw new Error('fixed')"),
        'interrupted': interrupted(),
        'recovery': native.eval("'ok'") == 'ok',
        'isolated': native.eval("globalThis.testMarker = 42; 'ok'") == 'ok'
                    and native.eval("typeof testMarker") == 'undefined',
        'limits': rejected("'ok'", 0) and rejected(' ' * (8 * 1024 * 1024 + 1))
                  and rejected('42') and rejected("'x'.repeat(4194305)"),
        'clone': native.eval("const a={x:undefined}; a.self=a; const b=structuredClone(a); String(b!==a && b.self===b && 'x' in b)") == 'true',
        'no_host': native.eval("JSON.stringify([typeof require, typeof process, typeof fetch])") == '["undefined","undefined","undefined"]',
    }
    return {'ok': all(checks.values()), 'version': native.version(), **checks}
