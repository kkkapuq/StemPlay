"""Separate one local song into StemPlay's six practice stems."""
import argparse
import os
import signal
import tempfile
from pathlib import Path

import numpy as np
import soundfile as sf
from demucs_mlx.api import Separator


ROLES = ("vocals", "drums", "bass", "guitar", "piano", "other")


def separate(song, destination):
    if destination.exists():
        raise FileExistsError(f"Choose a new output directory: {destination}")
    if not song.is_file():
        raise FileNotFoundError(song)
    with Separator(model="htdemucs_6s", batch_size=1, seed=0) as separator:
        original, stems = separator.separate_audio_file(song)
        if set(stems) != set(ROLES):
            raise ValueError(f"Unexpected sources: {list(stems)}")
        with tempfile.TemporaryDirectory(dir=destination.parent) as staging:
            folder = Path(staging) / "tracks"
            folder.mkdir()
            for role in ROLES:
                audio = stems[role]
                if audio.shape != original.shape:
                    raise ValueError(f"Unaligned source: {role}")
                samples = np.asarray(audio).T
                if not np.isfinite(samples).all():
                    raise ValueError(f"Invalid samples: {role}")
                sf.write(folder / f"{role}.wav", samples, separator.samplerate, subtype="FLOAT")
            if destination.exists():
                raise FileExistsError(destination)
            os.rename(folder, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("song", type=Path)
    parser.add_argument("destination", type=Path, help="New directory under an existing parent")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    separate(args.song, args.destination)
