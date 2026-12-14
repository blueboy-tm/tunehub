"""Offline smoke test of the in-process CPython -> JavaScriptCore interface."""

import json
import sys


def _raises(error, callback):
    try:
        callback()
    except error:
        return True
    except Exception:
        return False
    return False


def run():
    import _tunehub_jsc as js

    report = {'version': js.version()}
    report['builtin'] = '_tunehub_jsc' in sys.builtin_module_names
    report['eval'] = json.loads(js.eval('JSON.stringify([6 * 7, String(2n ** 10n)])')) == [42, '1024']
    report['unicode'] = js.eval(r"'\u0633\u0644\u0627\u0645\u0000\u{1F3B5}'") == 'سلام\0🎵'
    report['exception'] = _raises(RuntimeError, lambda: js.eval("throw new Error('fixed smoke')"))
    # Public API cannot interrupt executing JS. Never run an infinite loop here.
    report['hard_deadline'] = False
    report['hard_heap_limit'] = False
    report['recovery'] = js.eval('String(6 * 7)') == '42'
    report['isolated'] = (js.eval("globalThis.tunehubMarker = 1; 'set'") == 'set'
                          and js.eval('typeof globalThis.tunehubMarker') == 'undefined')
    report['limits'] = (
        _raises(ValueError, lambda: js.eval("'x'", 0))
        and _raises(ValueError, lambda: js.eval("'x'", 30001))
        and _raises(TypeError, lambda: js.eval('42'))
        and _raises(TypeError, lambda: js.eval(42))
        and _raises(ValueError, lambda: js.eval(' ' * (8 * 1024 * 1024 + 1)))
        and _raises(ValueError, lambda: js.eval("'x'.repeat(4 * 1024 * 1024 + 1)"))
    )
    report['clone'] = js.eval("const a={x:undefined}; a.self=a; const b=structuredClone(a); String(b!==a && b.self===b && 'x' in b)") == 'true'
    report['no_host'] = js.eval("JSON.stringify([typeof require, typeof process, typeof fetch])") == '["undefined","undefined","undefined"]'
    report['ok'] = report['version'] == '1.0.0' and all(
        value is True for key, value in report.items() if key not in ('version', 'hard_deadline', 'hard_heap_limit'))
    return report
