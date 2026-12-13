"""Print a scalar build-time pin from the shared runtime lock."""
import json
import sys

from prepare_runtime import LOCK

value = json.loads(LOCK.read_text())
for key in sys.argv[1:]:
    value = value[key]
if not isinstance(value, str):
    raise ValueError('expected a string runtime pin')
print(value)
