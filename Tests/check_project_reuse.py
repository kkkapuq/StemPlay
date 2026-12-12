"""Integration check using the local 35-second M0.3 fixture and model."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


def main():
    binary = Path(".build/StemMixerTests").resolve()
    with tempfile.TemporaryDirectory() as temporary:
        workspace = Path(temporary)
        library = workspace / "library"
        source = workspace / "song.wav"
        shutil.copyfile(".build/m03/mix.wav", source)

        def run(executable, mode, path):
            subprocess.run([executable, "--project-test", mode, library, path], check=True)

        run(binary, "cancel", source)
        assert not library.exists() or not list(library.iterdir())
        run(binary, "create", source)
        folder, = library.iterdir()
        manifest = folder / "project.json"

        def wav_identity():
            return {p.name: (p.stat().st_ino, p.stat().st_mtime_ns)
                    for p in (folder / "stems").iterdir()}

        original = wav_identity()
        standalone = workspace / "standalone" / "bin" / "check"
        standalone.parent.mkdir(parents=True)
        shutil.copy2(binary, standalone)
        run(standalone, "reuse", source)
        moved = source.with_name("renamed.wav")
        source.rename(moved)
        run(standalone, "reuse", moved)
        source.write_bytes(b"different contents, same name")
        run(standalone, "miss", source)
        moved.unlink()
        run(standalone, "project", manifest)
        assert wav_identity() == original and len(original) == 6
        assert list(library.iterdir()) == [folder]

        bass = folder / "stems" / "bass.wav"
        displaced = workspace / "bass.wav"
        bass.rename(displaced)
        run(standalone, "damaged", manifest)
        displaced.rename(bass)
        run(standalone, "project", manifest)
        assert wav_identity() == original

        backup = manifest.read_bytes()
        data = json.loads(backup)
        data["schemaVersion"] = 999
        manifest.write_text(json.dumps(data))
        run(standalone, "damaged", manifest)
        manifest.write_bytes(backup)
        with (folder / "stems" / "bass.wav").open("r+b") as audio:
            audio.seek(-10, 2)
            byte = audio.read(1)
            audio.seek(-1, 1)
            audio.write(bytes([byte[0] ^ 1]))
        run(standalone, "damaged", manifest)
        print("PASS: worker-free restart, unchanged WAVs, renamed and missing original")


if __name__ == "__main__":
    main()
