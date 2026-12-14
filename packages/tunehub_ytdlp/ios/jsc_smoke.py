"""Offline smoke test of CPython -> WebKit JavaScript worker."""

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

    report = {'version': js.version(), 'transport': js.transport()}
    report['builtin'] = '_tunehub_jsc' in sys.builtin_module_names
    report['eval'] = json.loads(js.eval('JSON.stringify([6 * 7, String(2n ** 10n)])')) == [42, '1024']
    report['unicode'] = js.eval(r"'\u0633\u0644\u0627\u0645\u0000\u{1F3B5}'") == 'سلام\0🎵'
    report['exception'] = _raises(RuntimeError, lambda: js.eval("throw new Error('fixed smoke')"))
    # Fixed finite stall. Require page-level termination and fresh recovery.
    # Never intentionally exhaust memory or run an unbounded script.
    try:
        js.eval("const end=Date.now()+8000; while(Date.now()<end){}; 'late'", 5000)
        report['worker_deadline'] = False
    except TimeoutError as exc:
        report['worker_deadline'] = str(exc) == 'JavaScript worker deadline exceeded'
    report['hard_deadline'] = False  # no public WebKit process-kill guarantee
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
    report['no_host'] = js.eval("String([typeof require, typeof process, typeof fetch, typeof XMLHttpRequest, typeof WebSocket, typeof importScripts, typeof Worker, typeof postMessage, typeof document, typeof window].every(x=>x==='undefined'))") == 'true'
    # Probe the policy independently of the hidden own importScripts property.
    # A local data URL needs no network and contains only a fixed marker.
    report['csp'] = js.eval("""
        (() => { let proto=Object.getPrototypeOf(self), load;
          while(proto && !load) {
            const desc=Object.getOwnPropertyDescriptor(proto,'importScripts');
            if(desc && typeof desc.value==='function') load=desc.value;
            proto=Object.getPrototypeOf(proto);
          }
          if(!load) return 'unavailable';
          try { load.call(self,'data:text/javascript,globalThis.tunehubForbidden=1'); }
          catch(_) { return String(typeof globalThis.tunehubForbidden==='undefined'); }
          return 'false';
        })()
    """) == 'true'
    report['ok'] = report['version'] == '1.0.0' and report['transport'] == 'webkit_worker' and all(
        value is True for key, value in report.items() if key not in ('version', 'transport', 'hard_deadline', 'hard_heap_limit'))
    return report
