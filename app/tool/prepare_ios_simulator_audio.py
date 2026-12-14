#!/usr/bin/env python3
"""Build a local iOS simulator AudioUnit candidate without changing the pub cache.

Requires macOS arm64, Xcode, Python 3.12+, and the upstream build tools.
This is a developer-only candidate; do not publish the resulting binaries.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import tarfile

UPSTREAM = "https://github.com/media-kit/libmpv-darwin-build.git"
REVISION = "4286f5557bdccc0747030e3c376ce5cd160a96a0"
TAG = "v0.6.0"
PLUGIN = "media_kit_libs_ios_video"
PLUGIN_VERSION = "1.1.4"
PLUGIN_HASH = "b5382994eb37a4564c368386c154ad70ba0cc78dacdd3fb0cd9f30db6d837991"
FRAMEWORK_HASH = "a95bc18508af26136b8a408341c05b5585d644ec013f00ac07db09d2e28d36ae"
FRAMEWORK_URL = ("https://github.com/media-kit/libmpv-darwin-build/releases/download/"
                 "v0.6.0/libmpv-xcframeworks_v0.6.0_ios-universal-video-default.tar.gz")


def run(*args, cwd=None, capture=False):
    return subprocess.run([str(a) for a in args], cwd=cwd, check=True,
                          text=True, capture_output=capture).stdout


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def download(url, path, expected):
    run("curl", "--fail", "--location", "--silent", "--show-error",
        "--proto", "=https", "--proto-redir", "=https", "-o", path, url)
    if sha(path) != expected:
        raise RuntimeError("Pinned artifact checksum mismatch: " + path.name)


def unpack(archive, destination):
    destination.mkdir()
    with tarfile.open(archive, "r:gz") as tar:
        tar.extractall(destination, filter="data")


def enable_simulator_audio(source):
    before = '''elif [ "${OS}" == "ios" ]; then
    OPTIONS+=("${IOS_OPTIONS[@]}")
    if [ "${VARIANT}" == "video" ]; then
        OPTIONS+=("${IOS_VIDEO_OPTIONS[@]}")
    fi
fi'''
    after = before[:-2] + '''elif [ "${OS}" == "iossimulator" ]; then
    # AudioUnit works independently of the simulator's disabled GL interop.
    OPTIONS+=("${IOS_OPTIONS[@]}")
fi'''
    if source.count(before) != 1 or '-Daudiounit=enabled' not in source:
        raise RuntimeError("Unexpected upstream mpv build options")
    return source.replace(before, after)


def exported_mpv_symbols(binary):
    output = run("nm", "-arch", "arm64", "-gU", binary, capture=True)
    return {line.split()[-1] for line in output.splitlines()
            if line.split() and line.split()[-1].startswith("_mpv_")}


def linked_libraries(binary):
    output = run("otool", "-arch", "arm64", "-L", binary, capture=True)
    return {line.strip().split(" (", 1)[0] for line in output.splitlines()[1:]
            if " (compatibility version " in line}


def simulator_binary(xcframework):
    with (xcframework / "Info.plist").open("rb") as stream:
        libraries = plistlib.load(stream)["AvailableLibraries"]
    matches = [lib for lib in libraries
               if lib.get("SupportedPlatform") == "ios"
               and lib.get("SupportedPlatformVariant") == "simulator"
               and "arm64" in lib["SupportedArchitectures"]]
    if len(matches) != 1:
        raise RuntimeError("Unexpected simulator XCFramework slices")
    lib = matches[0]
    return xcframework / lib["LibraryIdentifier"] / lib["LibraryPath"] / "Mpv"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-dir", type=Path, required=True,
                        help="new directory outside the checkout, without spaces")
    parser.add_argument("--activate", action="store_true",
                        help="write a local pubspec_overrides.yaml after successful preparation")
    args = parser.parse_args()
    app = Path(__file__).resolve().parents[1]
    work = args.work_dir.expanduser().resolve()
    override = app / "pubspec_overrides.yaml"
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise SystemExit("This candidate targets Apple Silicon macOS only")
    if work.exists() or any(char.isspace() for char in str(work)) or app.parent in work.parents:
        raise SystemExit("Choose a new whitespace-free directory outside TuneHub")
    if args.activate and override.exists():
        raise SystemExit("Existing pubspec_overrides.yaml will not be overwritten")
    for tool in ("git", "curl", "make", "go", "cmake", "meson", "ninja", "nasm",
                 "xcodebuild", "xcrun", "lipo", "nm", "otool", "strings"):
        if not shutil.which(tool):
            raise SystemExit("Missing build prerequisite: " + tool)
    work.mkdir(parents=True)
    upstream = work / "source"
    run("git", "clone", "--depth", "1", "--branch", TAG, UPSTREAM, upstream)
    if run("git", "rev-parse", "HEAD", cwd=upstream, capture=True).strip() != REVISION:
        raise RuntimeError("Pinned upstream revision mismatch")
    build = upstream / "scripts/mpv/build.sh"
    build.write_text(enable_simulator_audio(build.read_text()))

    # Rebuild only the ARM64 simulator variant, not all platforms or flavors.
    target = "build/intermediate/frameworks_iossimulator-arm64-video-default"
    run("make", "VERSION=" + TAG, "PROJECT_DIR=" + str(upstream), target, cwd=upstream)
    rebuilt = upstream / target / "Mpv.framework/Mpv"
    if run("lipo", "-archs", rebuilt, capture=True).strip() != "arm64":
        raise RuntimeError("Rebuilt library is not ARM64")
    build_version = run("xcrun", "vtool", "-show-build", rebuilt, capture=True)
    if "IOSSIMULATOR" not in build_version:
        raise RuntimeError("Rebuilt library does not target the simulator")
    if "AudioUnit (iOS)" not in run("strings", rebuilt, capture=True):
        raise RuntimeError("Rebuilt library has no AudioUnit driver marker")

    # Keep every other native dependency and the physical-device slice at
    # the exact original checksummed package. Never modify the shared cache.
    archive = work / "plugin.tar.gz"
    download("https://pub.dev/api/archives/" + PLUGIN + "-" + PLUGIN_VERSION + ".tar.gz",
             archive, PLUGIN_HASH)
    plugin = work / PLUGIN
    unpack(archive, plugin)
    makefile = plugin / "ios/Makefile"
    original = makefile.read_text()
    if ("MPV_XCFRAMEWORKS_VERSION=" + TAG not in original
            or FRAMEWORK_HASH not in original):
        raise RuntimeError("Published plugin does not match the pinned build")
    native_archive = work / "original-frameworks.tar.gz"
    download(FRAMEWORK_URL, native_archive, FRAMEWORK_HASH)
    extracted = work / "frameworks"
    unpack(native_archive, extracted)
    matches = list(extracted.rglob("Mpv.xcframework"))
    if len(matches) != 1:
        raise RuntimeError("Unexpected original framework archive")
    frameworks = plugin / "ios/Frameworks"
    frameworks.mkdir(exist_ok=True)
    for framework in matches[0].parent.glob("*.xcframework"):
        shutil.copytree(framework, frameworks / framework.name, symlinks=True)
    binary = simulator_binary(frameworks / "Mpv.xcframework")
    exports = exported_mpv_symbols(binary)
    if "_mpv_create" not in exports or not exports <= exported_mpv_symbols(rebuilt):
        raise RuntimeError("Rebuilt library is missing original libmpv exports")
    old_links = linked_libraries(binary)
    new_links = linked_libraries(rebuilt)
    if "@rpath/Mpv.framework/Mpv" not in new_links:
        raise RuntimeError("Unexpected libmpv install name")
    if any(not link.startswith(("/System/Library/", "/usr/lib/"))
           for link in new_links - old_links):
        raise RuntimeError("Rebuilt library introduced non-system dependencies")
    old_x86 = work / "old-x86"
    new_x86 = work / "new-x86"
    merged = work / "merged"
    run("lipo", binary, "-thin", "x86_64", "-output", old_x86)
    run("lipo", binary, "-replace", "arm64", rebuilt, "-output", merged)
    run("lipo", merged, "-thin", "x86_64", "-output", new_x86)
    if sha(old_x86) != sha(new_x86):
        raise RuntimeError("Original x86_64 slice changed")
    shutil.copyfile(merged, binary)
    symlinks = frameworks / ".symlinks/mpv"
    symlinks.mkdir(parents=True, exist_ok=True)
    script = plugin / "ios/create_framework_symlinks.sh"
    script.write_text(script.read_text().replace("\r\n", "\n"))
    run("sh", script, "Frameworks/Mpv.xcframework", "Frameworks/.symlinks/mpv",
        cwd=plugin / "ios")
    # The local candidate must not re-download and overwrite the corrected slice.
    makefile.write_text("all:\n\t@test -d Frameworks/Mpv.xcframework\n"
                        "\t@test -d Frameworks/.symlinks/mpv\n")
    evidence = {"upstream": REVISION, "plugin_sha256": PLUGIN_HASH,
                "original_frameworks_sha256": FRAMEWORK_HASH,
                "rebuilt_arm64_sha256": sha(rebuilt), "merged_mpv_sha256": sha(binary)}
    (work / "evidence.json").write_text(json.dumps(evidence, indent=2) + "\n")
    yaml = "dependency_overrides:\n  " + PLUGIN + ":\n    path: " + json.dumps(str(plugin)) + "\n"
    if args.activate:
        # Exclusive creation also guards against a file created during the build.
        with override.open("x") as stream:
            stream.write(yaml)
        print("Local override installed. Run flutter pub get and rebuild iOS.")
    else:
        print("Candidate built. To activate locally, add to app/pubspec_overrides.yaml:")
        print(yaml)
    print("Run tool/ios_audio_smoke.dart; audible output is not proven by the build.")


if __name__ == "__main__":
    main()
