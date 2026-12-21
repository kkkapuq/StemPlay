"""Exercise v1 migration, independent process reopen, cancellation and optional bounded disk."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    library = work / "library"
    package = work / "연습.stemplay"

    def run(mode, root=work):
        subprocess.run([".build/StemMixerTests", "--package-test", mode, root, package], check=True)
        assert not list(root.glob(".save-*"))

    run("create", library)
    shutil.rmtree(library)
    moved = work / "moved"
    moved.mkdir()
    package = package.rename(moved / "새 이름.stemplay")
    manifest = package / "project.json"
    original = manifest.read_bytes()
    run("open")
    run("cancel")
    run("copy")
    if "--disk" in sys.argv:
        image = work / "test.dmg"
        mount = work / "volume"
        mount.mkdir()
        subprocess.run(["hdiutil", "create", "-size", "64m", "-fs", "HFS+",
                        "-volname", "StemPlayPackageTest", image], check=True)
        subprocess.run(["hdiutil", "attach", "-nobrowse", "-mountpoint", mount, image], check=True)
        try:
            assert mount.stat().st_dev != work.stat().st_dev
            source = package
            package = mount / "previous.stemplay"
            shutil.copytree(source, package)
            free = shutil.disk_usage(mount).free
            with (mount / "fill").open("xb") as stream:
                stream.write(bytes(max(0, free - 4 * 1024 * 1024)))
            run("full", mount)
            assert (package / "project.json").read_bytes() == original
            run("open", mount)
            package = source
        finally:
            subprocess.run(["hdiutil", "detach", mount], check=True)
    assert manifest.read_bytes() == original
    run("open")
    manifest.write_text(json.dumps(dict(json.loads(original), masterVolume=1.1)))
    run("damaged")
    manifest.write_text(json.dumps(dict(json.loads(original), monitorVolume=-0.1)))
    run("damaged")
    manifest.write_text(json.dumps(dict(json.loads(original), monitorVolume=2.01)))
    run("damaged")
    manifest.write_text(json.dumps(dict(json.loads(original), schemaVersion=99)))
    run("damaged")
    manifest.write_bytes(original)
    (package / "stems" / "bass.wav").unlink()
    run("damaged")
