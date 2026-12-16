"""Check mixer save and recovery on a bounded macOS disk image."""
import errno
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def check(work):
    binary = Path(".build/StemMixerTests").resolve()
    library = work / "library"
    fixture = Path(".build/m03/mix.wav")
    subprocess.run([binary, "--project-test", "create", library, fixture], check=True)
    original, = library.iterdir()
    image = work / "test.dmg"
    mount = work / "volume"
    mount.mkdir()
    subprocess.run(["hdiutil", "create", "-size", "128m", "-fs", "HFS+",
                    "-volname", "StemPlayTest", image], check=True)
    subprocess.run(["hdiutil", "attach", "-nobrowse", "-mountpoint", mount, image], check=True)
    try:
        assert mount.stat().st_dev != work.stat().st_dev
        project = mount / "project"
        shutil.copytree(original, project)
        manifest = project / "project.json"
        new_song = work / "new.wav"
        shutil.copyfile(fixture, new_song)
        # Trailing bytes change the cache key while preserving the WAV audio.
        with new_song.open("ab") as stream:
            stream.write(b"disk-full import")
        free = shutil.disk_usage(mount).free
        stem_bytes = sum(path.stat().st_size for path in (project / "stems").glob("*.wav"))
        assert new_song.stat().st_size < free < stem_bytes
        subprocess.run([binary, "--project-test", "import-full", mount, new_song], check=True)
        assert list(mount.glob(".import-*")) == []
        assert [path for path in mount.iterdir() if (path / "project.json").is_file()] == [project]
        assert manifest.read_bytes() == (original / "project.json").read_bytes()
        filler = mount / "filler"
        with filler.open("xb", buffering=0) as stream:
            for size in (1024 * 1024, 4096, 1):
                block = bytes(size)
                try:
                    while stream.tell() < 128 * 1024 * 1024:
                        stream.write(block)
                except OSError as error:
                    if error.errno != errno.ENOSPC:
                        raise
        assert os.statvfs(mount).f_bavail == 0
        for mode in ("full", "project"):
            subprocess.run([binary, "--project-test", mode, mount, manifest], check=True)
            assert manifest.read_bytes() == (original / "project.json").read_bytes()
    finally:
        subprocess.run(["hdiutil", "detach", mount], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temporary:
        check(Path(temporary))
