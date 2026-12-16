"""Local separation, synthetic instrument takes and worker-free relaunch."""
from pathlib import Path
import shutil
import subprocess
import tempfile

binary = Path(".build/StemMixerTests").resolve()
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    library = work / "library"
    isolated = work / "standalone" / "bin" / "check"
    isolated.parent.mkdir(parents=True)
    shutil.copy2(binary, isolated)
    wav = work / "mix.wav"
    shutil.copyfile(".build/m03/mix.wav", wav)
    shutil.copyfile(".build/m03/import-demo.mp3", work / "mix.mp3")
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", wav, work / "mix.m4a"], check=True)
    subprocess.run([binary, "--import-test", "fixtures", work, wav], check=True)
    for name in ("backing.mp4", "mix.m4a", "mix.wav", "mix.mp3"):
        source = work / name
        before = source.read_bytes()
        subprocess.run([binary, "--import-test", "record", library, source], check=True)
        assert source.read_bytes() == before
        moved = source.rename(work / ("renamed-" + name))
        mode = "package" if name == "backing.mp4" else "restore"
        subprocess.run([isolated, "--import-test", mode, library, moved], check=True)
        assert not list(library.glob(".import-*"))
    assert len(list(library.glob("*/practice.json"))) == 4
    assert len(list((work / "copy.stemplay" / "takes").glob("*.wav"))) == 2
