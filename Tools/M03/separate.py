"""Separate one local song into StemPlay's six practice stems."""
import argparse
import errno
import os
import shutil
import signal
import tempfile
from pathlib import Path

import numpy as np
import soundfile as sf
from demucs_mlx.api import Separator


DISK_FULL_MESSAGE = "디스크 공간이 부족합니다. 공간을 확보한 뒤 다시 시도해 주세요."

ROLES = ("vocals", "drums", "bass", "guitar", "piano", "other")


def separate(song, destination):
    if destination.exists():
        raise FileExistsError(f"Choose a new output directory: {destination}")
    if not song.is_file():
        raise FileNotFoundError(song)
    # demucs-mlx writes verification stamps beside the weights. Keep the
    # signed app read-only, even after a Finder copy to a writable folder.
    if models := os.environ.get("STEMPLAY_MODELS"):
        with tempfile.TemporaryDirectory(dir=destination.parent) as cache:
            for name in ("htdemucs_6s.safetensors", "htdemucs_6s_config.json"):
                (Path(cache) / name).symlink_to(Path(models) / name)
            os.environ["DEMUCS_MLX_CACHE_DIR"] = cache
            run_separator(song, destination)
    else:
        run_separator(song, destination)


def run_separator(song, destination):
    with Separator(model="htdemucs_6s", batch_size=1, seed=0) as separator:
        original, stems = separator.separate_audio_file(song)
        if set(stems) != set(ROLES):
            raise ValueError(f"Unexpected sources: {list(stems)}")
        # FLOAT WAV uses four bytes per sample, plus container metadata.
        payload_size = original.size * np.dtype("float32").itemsize
        if shutil.disk_usage(destination.parent).free < payload_size * len(ROLES):
            raise OSError(errno.ENOSPC, DISK_FULL_MESSAGE)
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
                path = folder / f"{role}.wav"
                try:
                    sf.write(path, samples, separator.samplerate, subtype="FLOAT")
                except sf.LibsndfileError:
                    # libsndfile may report a generic system error after a short write.
                    allocated = path.stat().st_blocks * 512 if path.exists() else 0
                    free = shutil.disk_usage(folder).free
                    if free == 0 or free + allocated < payload_size:
                        raise OSError(errno.ENOSPC, DISK_FULL_MESSAGE) from None
                    raise
            if destination.exists():
                raise FileExistsError(destination)
            os.rename(folder, destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("song", type=Path)
    parser.add_argument("destination", type=Path, help="New directory under an existing parent")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        separate(args.song, args.destination)
    except OSError as error:
        if error.errno != errno.ENOSPC:
            raise
        parser.exit(1, DISK_FULL_MESSAGE + "\n")
