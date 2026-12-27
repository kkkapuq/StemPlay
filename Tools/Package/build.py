"""Build a local, ad-hoc signed arm64 image from the pinned offline installation."""
import hashlib
import importlib.metadata
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import sysconfig
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / ".build"
RELEASE = BUILD / "personal"
TOOLS = ROOT / "Tools"
DIST = ROOT / "dist"
# Published by demucs-mlx 1.6.1 in demucs_mlx/hub.py. Do not trust a local stamp.
MODEL = {
    "htdemucs_6s.safetensors": "d298f7f746bf53c21baad44fb08e88807ef47feb551dd22f1601a546c85b8e02",
    "htdemucs_6s_config.json": "d5e18c0209be583027d6eb5ec3013a02cd7ef55bc3096e644d8d3577d92e9bd0",
}


def run(*args):
    subprocess.run(args, check=True)


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def copy(src, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dest)
    dest.chmod(0o755 if os.access(src, os.X_OK) else 0o644)


def python_files(stdlib):
    source = Path(sysconfig.get_path("stdlib"))
    ignore = shutil.ignore_patterns("site-packages", "__pycache__", "*.pyc", "config-*-darwin",
                                     "ensurepip", "idlelib", "tkinter", "test", "tests",
                                     "_test*.so", "_sqlite3.*.so", "sqlite3", "turtledemo")
    shutil.copytree(source, stdlib, ignore=ignore, copy_function=shutil.copyfile)
    # Use the installed RECORDs instead of copying a virtualenv or its launchers.
    for line in (TOOLS / "M03/requirements.txt").read_text().splitlines():
        package, version = line.split("==")
        dist = importlib.metadata.distribution(package)
        if dist.version != version or not dist.files:
            raise ValueError(f"Expected {line}, found {dist.version}")
        for path in dist.files:
            if path.is_absolute() or set(path.parts) & {"..", "__pycache__", "tests", "test"}:
                continue
            if path.suffix in {".pyc", ".a", ".h", ".hpp"} or path.name == "direct_url.json":
                continue
            src = Path(dist.locate_file(path))
            if not src.resolve().is_relative_to(Path(sys.prefix).resolve()):
                raise ValueError(f"Outside the build environment: {src}")
            copy(src, stdlib / "site-packages" / path)


def libraries(binary):
    output = subprocess.check_output(["otool", "-L", binary], text=True)
    return [line.strip().split(" (compatibility version")[0]
            for line in output.splitlines() if line.startswith("\t")]


def embed(contents):
    resources = contents / "Resources"
    frameworks = contents / "Frameworks"
    notices = resources / "Licenses"
    stdlib = resources / "Python"
    python_files(stdlib)
    base = Path(sys.base_prefix)
    copy(base / "lib/python3.12/LICENSE.txt", notices / "Python.txt")
    library = frameworks / "libpython3.12.dylib"
    copy(base / "Python", library)
    run("install_name_tool", "-id", "@loader_path/../Frameworks/" + library.name, library)

    # Only these native dependencies may be sourced from the build machine.
    # Their own dependencies (e.g. libssl -> libcrypto) also need relocation.
    brew = Path("/opt/homebrew/opt")
    for formula, name in [("xz", "liblzma.5"), ("mpdecimal", "libmpdec.4"),
                          ("openssl@3", "libcrypto.3"), ("openssl@3", "libssl.3")]:
        binary = frameworks / (name + ".dylib")
        copy(brew / formula / "lib" / binary.name, binary)
        run("install_name_tool", "-id", "@rpath/" + binary.name, binary)
    copy(brew / "xz/COPYING.0BSD", notices / "liblzma.txt")
    copy(brew / "openssl@3/LICENSE.txt", notices / "OpenSSL.txt")
    header = (brew / "mpdecimal/include/mpdecimal.h").read_text()
    (notices / "mpdecimal.txt").write_text(header.split("*/", 1)[0] + "*/\n")
    copy(stdlib / "site-packages/demucs_mlx-1.6.1.dist-info/licenses/LICENSE", notices / "Demucs.txt")
    copy(TOOLS / "Package/NOTICES.txt", notices / "NOTICES.txt")
    copy(TOOLS / "M03/requirements.txt", notices / "requirements.txt")

    helper = contents / "Helpers/StemPlaySeparator"
    helper.parent.mkdir()
    run("xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=26.2", "-O2",
        "-fobjc-arc", "-framework", "Foundation", "-I", sysconfig.get_path("include"),
        TOOLS / "Package/Separator.m", library, "-o", helper)
    native = [*stdlib.rglob("*.so"), *stdlib.rglob("*.dylib"), *frameworks.iterdir(), helper]
    for binary in native:
        binary.chmod(0o755)
        changes = []
        if binary.suffix == ".dylib" and libraries(binary)[0].startswith("/"):
            changes.extend(["-id", "@rpath/" + binary.name])
        for dep in libraries(binary):
            if dep.startswith(("/opt/homebrew/", "/usr/local/")):
                bundled = frameworks / Path(dep).name
                if not bundled.is_file():
                    raise ValueError(f"Unexpected dependency in {binary}: {dep}")
                changes.extend(["-change", dep, "@loader_path/" + os.path.relpath(bundled, binary.parent)])
        # mlx-audio-io compares its signed extension against the wheel RECORD.
        # Keep existing signatures byte-for-byte on unmodified wheel binaries.
        if changes:
            run("install_name_tool", *changes, binary)
        if changes or binary.parent == frameworks or binary == helper:
            run("codesign", "--force", "--sign", "-", binary)
        else:
            run("codesign", "--verify", "--strict", binary)


def assemble(work, image):
    app = image / "StemPlay.app"
    contents = app / "Contents"
    resources = contents / "Resources"
    copy(RELEASE / "Info.plist", contents / "Info.plist")
    copy(RELEASE / "StemPlay", contents / "MacOS/StemPlay")
    copy(TOOLS / "M03/separate.py", resources / "separate.py")
    for name, expected in MODEL.items():
        dest = resources / "Models" / name
        copy(BUILD / "m03/weights" / name, dest)
        if digest(dest) != expected:
            raise ValueError(f"Unexpected model content: {name}")
    iconset = work / "StemPlay.iconset"
    iconset.mkdir()
    run("xcrun", "clang", "-fobjc-arc", "-framework", "AppKit",
        TOOLS / "Package/Icon.m", "-o", work / "icon")
    run(work / "icon", iconset)
    run("iconutil", "-c", "icns", iconset, "-o", resources / "StemPlay.icns")
    embed(contents)
    run("codesign", "--force", "--sign", "-", app)
    run("codesign", "--verify", "--deep", "--strict", app)
    (image / "Applications").symlink_to("/Applications")


def main():
    if platform.machine() != "arm64" or sys.version_info[:2] != (3, 12):
        raise SystemExit("Build with Apple Silicon and the project's Python 3.12 environment.")
    version = plistlib.loads((RELEASE / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    with tempfile.TemporaryDirectory(dir=RELEASE) as tmp:
        work = Path(tmp)
        image = work / "image"
        assemble(work, image)
        dmg = work / f"StemPlay-{version}-arm64.dmg"
        run("hdiutil", "create", "-srcfolder", image, "-volname", f"StemPlay {version}",
            "-fs", "HFS+", "-format", "UDZO", dmg)
        run("hdiutil", "verify", "-quiet", dmg)
        checksum = dmg.with_suffix(".dmg.sha256")
        checksum.write_text(f"{digest(dmg)}  {dmg.name}\n")
        DIST.mkdir(exist_ok=True)
        for item in (dmg, checksum):
            item.replace(DIST / item.name)
        print(DIST / dmg.name)


if __name__ == "__main__":
    main()
