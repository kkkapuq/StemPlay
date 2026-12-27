"""Mount a personal build, copy it to a new location and test the bundled worker."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import wave

root = Path(__file__).resolve().parents[1]
dmg = root / "dist/StemPlay-1.0.0-arm64.dmg"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def verify(app):
    run("codesign", "--verify", "--deep", "--strict", app)
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    assert info["CFBundleShortVersionString"] == "1.0.0" and info["StemPlayStandalone"]
    assert (contents / "Resources" / info["CFBundleIconFile"]).is_file()
    binaries = [contents / "MacOS/StemPlay", contents / "Helpers/StemPlaySeparator",
                *app.rglob("*.so"), *app.rglob("*.dylib")]
    links = subprocess.check_output(["otool", "-L", *binaries], text=True)
    for line in links.splitlines():
        if line.startswith("\t"):
            assert line.strip().startswith(("/usr/lib/", "/System/", "@loader_path/", "@rpath/")), line
    for item in app.rglob("*"):
        assert not item.is_symlink(), item
        assert item.suffix.lower() not in {".pyc", ".wav", ".m4a", ".mp3", ".mp4", ".log"}, item
    print("PASS: signed relocated app, libraries, icon and payload", flush=True)


def check(work):
    install = work / "설치 테스트"
    install.mkdir()
    app = install / "StemPlay.app"
    # Detach before launching, so the image cannot supply missing files.
    with tempfile.TemporaryDirectory(dir=work) as directory:
        mount = Path(directory)
        run("hdiutil", "attach", "-readonly", "-nobrowse", "-quiet", "-mountpoint", mount, dmg)
        try:
            assert os.readlink(mount / "Applications") == "/Applications"
            run("ditto", mount / app.name, app)
        finally:
            run("hdiutil", "detach", "-quiet", mount)
    verify(app)
    contents = app / "Contents"
    env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(work), TMPDIR=str(work),
               DEMUCS_MLX_NO_DOWNLOAD="1", HF_HUB_OFFLINE="1",
               STEMPLAY_MODELS=str(contents / "Resources/Models"))
    # Short non-musical fixture. No source or result is copied into the DMG.
    source = work / "테스트 입력.wav"
    with wave.open(str(source), "wb") as audio:
        audio.setparams((2, 2, 44100, 0, "NONE", "NONE"))
        audio.writeframes((b"\\x00\\x20" * 2 + bytes(4409 * 4)) * 40)
    result = work / "output"
    proc = run(contents / "Helpers/StemPlaySeparator", source, result,
               cwd=work, env=dict(env, DYLD_PRINT_LIBRARIES="1"), stderr=subprocess.PIPE,
               text=True, timeout=180)
    assert not any(p in proc.stderr for p in ("/opt/homebrew/", "/usr/local/", str(root)))
    assert {f.name for f in result.iterdir()} == {f"{s}.wav" for s in
            ("vocals", "drums", "bass", "guitar", "piano", "other")}
    assert all(f.stat().st_size >= 176400 * 8 for f in result.iterdir())
    run("codesign", "--verify", "--deep", "--strict", app)
    print("PASS: isolated worker, six stems, app signature intact after separation", flush=True)

    # Exercise SongSeparator -> Process -> ProjectStore with the same bundle
    # layout. Swap only the entry point in a disposable test copy.
    harness = work / "Harness.app"
    run("ditto", app, harness)
    binary = harness / "Contents/MacOS/StemPlay"
    binary.unlink()
    shutil.copy2(root / ".build/StemMixerTests", binary)
    run("codesign", "--force", "--sign", "-", harness)
    for mode in ("record", "restore"):
        run(binary, "--import-test", mode, work / "library", source, cwd=work, timeout=180,
            env={k: env[k] for k in ("HOME", "TMPDIR", "PATH")})
    assert not list((work / "library").glob(".import-*"))
    run("codesign", "--verify", "--deep", "--strict", harness)


if __name__ == "__main__":
    run("shasum", "-a", "256", "-c", dmg.name + ".sha256", cwd=dmg.parent)
    run("hdiutil", "verify", "-quiet", dmg)
    with tempfile.TemporaryDirectory() as directory:
        try:
            check(Path(directory))
        except subprocess.CalledProcessError as error:
            if error.stderr:
                print(error.stderr[-3500:])
            raise
