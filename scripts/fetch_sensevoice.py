"""Fetch just the pinned inference files, never model-side Python or requirements."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess

BASE = ("https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/"
        "resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/")
DEST = Path(__file__).resolve().parents[1] / ".build/sense"
FILES = [
    ("tokens.txt", 315894, "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc"),
    ("model.int8.onnx", 239233841, "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
]
FUNASR_BASE = ("https://huggingface.co/FunAudioLLM/SenseVoiceSmall/"
               "resolve/3847d57b6bdf2dd8875cb1508d2af43d80a16bf7/")
FUNASR_FILES = [
    ("am.mvn", 11203, "29b3c740a2c0cfc6b308126d31d7f265fa2be74f3bb095cd2f143ea970896ae5"),
    ("chn_jpn_yue_eng_ko_spectok.bpe.model", 377341, "aa87f86064c3730d799ddf7af3c04659151102cba548bce325cf06ba4da4e6a8"),
    ("config.yaml", 1855, "f71e239ba36705564b5bf2d2ffd07eece07b8e3f2bbf6d2c99d8df856339ac19"),
    ("configuration.json", 396, "02810a7f8e9e8aee10370a265f7e799728ce25b4c00cdbf4602b303ee395a38e"),
    ("model.pt", 936291369, "833ca2dcfdf8ec91bd4f31cfac36d6124e0c459074d5e909aec9cabe6204a3ea"),
]
CHUNK = 8 * 1024 * 1024


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for data in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(data)
    return digest.hexdigest()


def fetch(name, size, expected, base=BASE, dest=DEST):
    final = dest/name
    if final.is_file() and checksum(final) == expected:
        print("Verified", name, flush=True)
        return

    def chunk(start):
        path = dest/f"{name}.{start}.part"
        stop = min(size, start + CHUNK)
        if not path.exists() or path.stat().st_size != stop-start:
            subprocess.run(["curl", "-fsSL", "--retry", "3", "--proto", "=https", "--proto-redir", "=https",
                            "--connect-timeout", "15",
                            "--max-time", "150", "--range", f"{start}-{stop-1}", "-o", str(path),
                            base+name], check=True)
        if path.stat().st_size != stop-start:
            raise ValueError("Wrong chunk size")
        return path

    with ThreadPoolExecutor(max_workers=4) as pool:
        parts = list(pool.map(chunk, range(0, size, CHUNK)))
    assembling = dest/(name+".assembled.part")
    with assembling.open("wb") as out:
        for part in parts:
            out.write(part.read_bytes())
    if checksum(assembling) != expected:
        # Same-sized corrupt ranges would otherwise be reused on every retry.
        assembling.unlink()
        for part in parts:
            part.unlink()
        raise ValueError(f"Invalid SHA-256 for {name}")
    assembling.replace(final)
    for part in parts:
        part.unlink()
    print("Verified", name, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--funasr", action="store_true")
    funasr = parser.parse_args().funasr
    dest = DEST.parent/"funasr" if funasr else DEST
    dest.mkdir(exist_ok=True, parents=True)
    for spec in (FUNASR_FILES if funasr else FILES):
        fetch(*spec, base=FUNASR_BASE if funasr else BASE, dest=dest)
