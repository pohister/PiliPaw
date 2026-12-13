"""Pin and validate the local arm64 media SDK. No application data is copied."""

from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile


def digest(path):
    h = sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def describe(root):
    rows = {}
    for path in sorted(root.rglob("*")):
        key = str(path.relative_to(root))
        if path.is_symlink():
            if not path.resolve(strict=True).is_relative_to(root.resolve()):
                raise ValueError("链接指向 SDK 之外 " + key)
            rows[key] = "link:" + os.readlink(path)
        elif path.is_file() and path.name != ".DS_Store":
            rows[key] = digest(path)
    return rows


def copy(src, dst):
    subprocess.run(["ditto", src, dst], check=True)


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def snapshot(src, headers, target):
    plist = plistlib.loads((src / "Info.plist").read_bytes())
    copy(src / "Resources/AppIcon.icns", target / "AppIcon.icns")
    copy(headers / "mpv", target / "include/mpv")
    waiting, modules = ["Mpv"], {}
    while waiting:
        name = waiting.pop()
        if name in modules:
            continue
        folder = name + ".framework"
        original = src / "Frameworks" / folder
        binary = original / name
        deps = command("otool", "-arch", "arm64", "-L", str(binary))
        waiting.extend(re.findall(r"@rpath/(\w+)\.framework/", deps))
        copy(original, target / "Frameworks" / folder)
        info = plistlib.loads((original / "Resources/Info.plist").read_bytes())
        modules[name] = {"version": info.get("CFBundleShortVersionString"), "sha256": digest(binary)}
    versions = command("strings", str(target / "Frameworks/Mpv.framework/Mpv"))
    version = re.search(r"^mpv ([0-9]+\.[0-9]+\.[0-9]+)", versions, re.M)
    return {
        "application": plist["CFBundleShortVersionString"],
        "build": plist["CFBundleVersion"],
        "mpv": version[1] if version else "unknown",
        "architecture": "arm64",
        "frameworks": modules,
        "files": describe(target),
    }


def verify(root, expected):
    actual = describe(root)
    if expected != actual:
        differences = [k for k in sorted(expected.keys() | actual.keys()) if expected.get(k) != actual.get(k)]
        raise ValueError("SDK 与锁文件不符，请恢复相同的依赖。差异文件 " + ", ".join(differences[:4]))


def write(path, obj):
    path.write_text(json.dumps(obj, indent=2, sort_keys=True, ensure_ascii=False) + "\n")


def main():
    lock = Path("NativeSDK.lock.json")
    base = Path(os.environ.get("PILIPLUS_APP", "/Applications/PiliPlus.app")) / "Contents"
    headers = Path(os.environ.get("MPV_INCLUDE", "/opt/homebrew/opt/mpv/include"))
    cache = Path(".native-sdk")
    cache.mkdir(exist_ok=True)
    relock = "--lock" in sys.argv
    if not relock:
        expected = json.loads(lock.read_text())
        root = cache / digest(lock)
    if relock or not root.exists() or "MPV_INCLUDE" in os.environ or "PILIPLUS_APP" in os.environ:
        with tempfile.TemporaryDirectory(dir=cache) as temp:
            copied = Path(temp) / "snapshot"
            copied.mkdir()
            description = snapshot(base, headers, copied)
            if relock:
                expected = description
                write(lock, expected)
                root = cache / digest(lock)
            else:
                verify(copied, expected["files"])
            if not root.exists():
                copied.rename(root)
    verify(root, expected["files"])
    if "--check" in sys.argv or relock:
        print(f"mpv {expected['mpv']} · {len(expected['frameworks'])} frameworks · {digest(lock)}")
        return
    build = Path(".build")
    target = build / "PiliPlus Native.app/Contents"
    for name in expected["frameworks"]:
        relative = Path("Frameworks") / (name + ".framework")
        dest = target / relative
        prefix = str(relative) + "/"
        files = {k[len(prefix):]: v for k, v in expected["files"].items() if k.startswith(prefix)}
        if not dest.exists() or describe(dest) != files:
            if dest.exists():
                shutil.rmtree(dest)
            copy(root / relative, dest)
            verify(dest, files)
    copy(root / "AppIcon.icns", target / "Resources/AppIcon.icns")
    write(build / "build-environment.json", {
        "sdkLockSHA256": digest(lock),
        "swift": subprocess.check_output(["xcrun", "swiftc", "--version"],text=True, stderr=subprocess.STDOUT).strip(),
        "clang": command("xcrun", "clang", "--version").splitlines()[0],
        "sdk": command("xcrun", "--show-sdk-version"),
        "macOS": command("sw_vers", "-productVersion"),
        "target": "arm64-apple-macos26.0",
    })
    print((root / "include").resolve())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit("媒体依赖检查失败 · " + str(error))
