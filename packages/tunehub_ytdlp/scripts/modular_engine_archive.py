"""Build-host archive validation for the interpreted engine package."""

import ast
from email.parser import BytesParser
import hashlib
import io
from pathlib import PurePosixPath
import re
import stat
import tarfile
import zipfile


MAX_ARCHIVE = 16 * 1024 * 1024
MAX_EXPANDED = 64 * 1024 * 1024
MAX_MEMBER = 4 * 1024 * 1024
MAX_ENTRIES = 4096
FILE_MODE = stat.S_IFREG | 0o644
VENDOR_INFO = 'yt_dlp/extractor/youtube/jsc/_builtin/vendor/_info.py'
EJS_PROVIDER = 'yt_dlp/extractor/youtube/jsc/_builtin/ejs.py'
SOLVER = 'yt_dlp_ejs/yt/solver'
LICENSES = {'LICENSE', 'THIRD_PARTY_LICENSES.txt'}
VERSION = re.compile(r'[0-9]{1,4}(?:\.[0-9]{1,4}){2,3}')


class EnginePackageError(ValueError):
    """The candidate is malformed, untrusted or incompatible."""


def is_engine_version(value):
    return isinstance(value, str) and VERSION.fullmatch(value) is not None


def _name_parts(name):
    parts = name.split('/')
    if len(name) > 240 or len(parts) > 20 or not all(
        re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}', part)
        and not part.endswith('.') for part in parts
    ):
        raise EnginePackageError('invalid archive path')
    return parts


def _payload_path(name, ejs_version):
    parts = _name_parts(name)
    root, *relative = parts
    if not relative:
        raise EnginePackageError('file outside engine layout')
    if root in {'yt_dlp', 'yt_dlp_ejs'}:
        allowed = PurePosixPath(name).suffix in {'.py', '.js', '.md'}
    elif root == f'yt_dlp_ejs-{ejs_version}.dist-info':
        allowed = relative in (
            ['METADATA'], ['RECORD'], ['WHEEL'], ['licenses', 'LICENSE'],
        )
    else:
        allowed = root == 'licenses' and len(relative) == 1 and relative[0] in LICENSES
    if not allowed:
        raise EnginePackageError('unsupported engine file')


def _validate_paths(files, ejs_version):
    if len(files) > MAX_ENTRIES:
        raise EnginePackageError('too many engine files')
    # Preserve portable layouts and reject both case aliases and file-as-parent.
    paths = {}
    for name in files:
        _payload_path(name, ejs_version)
        parts = name.split('/')
        for i in range(1, len(parts) + 1):
            path = '/'.join(parts[:i])
            kind = (path, i == len(parts))
            previous = paths.setdefault(path.lower(), kind)
            if previous != kind:
                raise EnginePackageError('archive path collision')


def _read_member(source, size):
    if size > MAX_MEMBER:
        raise EnginePackageError('engine file exceeds size limit')
    data = source.read(size + 1)
    if len(data) != size:
        raise EnginePackageError('inconsistent archive entry size')
    return data


def _source_tar(archive):
    payload = {}
    seen = set()
    total = 0
    try:
        with tarfile.open(fileobj=io.BytesIO(archive), mode='r|gz') as tar:
            for count, entry in enumerate(tar, 1):
                name = entry.name
                parts = name.split('/')
                if (count > MAX_ENTRIES or total + entry.size > MAX_EXPANDED
                        or not name.isascii() or '\\' in name
                        or parts[0] != 'yt-dlp' or any(p in {'', '.', '..'} for p in parts)
                        or name.lower() in seen
                        or not (entry.isdir() or entry.isfile()) or entry.sparse):
                    raise EnginePackageError('invalid upstream source archive')
                seen.add(name.lower())
                total += entry.size
                if not entry.isfile():
                    continue
                relative = '/'.join(parts[1:])
                if relative in LICENSES:
                    relative = f'licenses/{relative}'
                elif not relative.startswith('yt_dlp/'):
                    continue
                with tar.extractfile(entry) as source:
                    payload[relative] = _read_member(source, entry.size)
    except (tarfile.TarError, OSError, EOFError) as exc:
        raise EnginePackageError('invalid upstream source archive') from exc
    return payload


def _read_zip(archive, ejs_version, *, wheel=False):
    payload = {}
    total = 0
    try:
        with zipfile.ZipFile(io.BytesIO(archive)) as zipped:
            entries = zipped.infolist()
            if len(entries) > MAX_ENTRIES:
                raise EnginePackageError('too many engine files')
            for entry in entries:
                mode = entry.external_attr >> 16
                name = entry.orig_filename
                valid_mode = (stat.S_IFMT(mode) in {0, stat.S_IFREG}
                              and mode & 0o7111 == 0) if wheel else (
                    entry.create_system == 3 and entry.external_attr == FILE_MODE << 16
                )
                if (name != entry.filename or name in payload or not valid_mode
                        or entry.is_dir() or entry.flag_bits & 1
                        or (not wheel and (entry.extra or entry.comment or entry.flag_bits))
                        or entry.compress_type not in {zipfile.ZIP_DEFLATED, zipfile.ZIP_STORED}
                        or total + entry.file_size > MAX_EXPANDED):
                    raise EnginePackageError('invalid ZIP entry')
                _payload_path(name, ejs_version)
                if wheel and not (
                    name.startswith('yt_dlp_ejs/')
                    or name.startswith(f'yt_dlp_ejs-{ejs_version}.dist-info/')
                ):
                    raise EnginePackageError('unexpected file in EJS wheel')
                with zipped.open(entry) as source:
                    payload[name] = _read_member(source, entry.file_size)
                total += entry.file_size
    except (zipfile.BadZipFile, OSError, RuntimeError, NotImplementedError) as exc:
        raise EnginePackageError('invalid engine ZIP') from exc
    _validate_paths(payload, ejs_version)
    return payload


def _literal(source, name):
    values = [
        ast.literal_eval(node.value) for node in ast.parse(source).body
        if isinstance(node, ast.Assign)
        and any(isinstance(target, ast.Name) and target.id == name for target in node.targets)
    ]
    if len(values) != 1:
        raise EnginePackageError('missing or ambiguous upstream constant')
    return values[0]


def _validate_engine(payload, yt_dlp_version, ejs_version):
    try:
        if not {'yt_dlp/__init__.py', 'yt_dlp_ejs/__init__.py',
                'licenses/LICENSE', f'yt_dlp_ejs-{ejs_version}.dist-info/licenses/LICENSE'
                }.issubset(payload):
            raise EnginePackageError('missing required engine files')
        metadata = BytesParser().parsebytes(
            payload[f'yt_dlp_ejs-{ejs_version}.dist-info/METADATA'], headersonly=True,
        )
        if (_literal(payload['yt_dlp/version.py'], '__version__') != yt_dlp_version
                or _literal(payload['yt_dlp_ejs/_version.py'], 'version') != ejs_version
                or metadata.get_all('Version') != [ejs_version]
                or metadata.get_all('Name') != ['yt-dlp-ejs']):
            raise EnginePackageError('engine version mismatch')
        vendor = payload[VENDOR_INFO]
        vendor_version = _literal(vendor, 'VERSION')
        # Upstream accepts the same major/minor series plus its exact script
        # hashes. The signed manifest still pins the exact EJS wheel version.
        if (not is_engine_version(vendor_version) or not is_engine_version(ejs_version)
                or vendor_version.split('.')[:2] != ejs_version.split('.')[:2]):
            raise EnginePackageError('EJS version differs from yt-dlp vendor series')
        hashes = _literal(vendor, 'HASHES')
        if not isinstance(hashes, dict):
            raise EnginePackageError('invalid EJS vendor hashes')
        for part in ('core', 'lib'):
            script = payload[f'{SOLVER}/{part}.min.js'].decode('utf-8')
            # Upstream reads text resources using universal newline handling.
            script = script.replace('\r\n', '\n').replace('\r', '\n')
            if hashlib.sha3_512(script.encode()).hexdigest() != hashes.get(f'yt.solver.{part}.min.js'):
                raise EnginePackageError('EJS script differs from yt-dlp vendor hash')
        for required in ('yt_dlp/globals.py', 'yt_dlp/utils/_jsruntime.py',
                         'yt_dlp/extractor/youtube/jsc/provider.py',
                         'yt_dlp/extractor/youtube/jsc/_registry.py',
                         'yt_dlp/extractor/youtube/pot/_provider.py'):
            if required not in payload:
                raise EnginePackageError('missing embedded V8 provider interface')
        classes = [
            node for node in ast.parse(payload[EJS_PROVIDER]).body
            if isinstance(node, ast.ClassDef) and node.name == 'EJSBaseJCP'
        ]
        if len(classes) != 1 or not any(
            isinstance(node, ast.FunctionDef) and node.name == '_run_js_runtime'
            for node in classes[0].body
        ):
            raise EnginePackageError('unsupported embedded V8 EJS provider hook')
    except EnginePackageError:
        raise
    except (KeyError, ValueError, SyntaxError, TypeError) as exc:
        raise EnginePackageError('invalid engine compatibility metadata') from exc


def build_archive(source, wheel, yt_dlp_version, ejs_version):
    payload = _source_tar(source)
    payload.update(_read_zip(wheel, ejs_version, wheel=True))
    _validate_paths(payload, ejs_version)
    if sum(map(len, payload.values())) > MAX_EXPANDED:
        raise EnginePackageError('engine files exceed size limit')
    _validate_engine(payload, yt_dlp_version, ejs_version)
    output = io.BytesIO()
    with zipfile.ZipFile(output, 'w') as zipped:
        for name, data in sorted(payload.items()):
            entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = FILE_MODE << 16
            zipped.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
    if output.tell() > MAX_ARCHIVE:
        raise EnginePackageError('compressed engine exceeds size limit')
    return output.getvalue()


def verify_archive(archive, yt_dlp_version, ejs_version):
    if len(archive) > MAX_ARCHIVE:
        raise EnginePackageError('compressed engine exceeds size limit')
    payload = _read_zip(archive, ejs_version)
    _validate_engine(payload, yt_dlp_version, ejs_version)
    return payload
