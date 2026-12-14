"""Download only the pinned SenseVoice model and vocabulary, with resumable chunks."""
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
CHUNK = 8 * 1024 * 1024


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for data in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(data)
    return digest.hexdigest()


def fetch(name, size, expected):
    final = DEST/name
    if final.is_file() and checksum(final) == expected:
        print("Verified", name, flush=True)
        return

    def chunk(start):
        path = DEST/f"{name}.{start}.part"
        stop = min(size, start + CHUNK)
        if not path.exists() or path.stat().st_size != stop-start:
            subprocess.run(["curl", "-fsSL", "--retry", "3", "--proto", "=https", "--connect-timeout", "15",
                            "--max-time", "150", "--range", f"{start}-{stop-1}", "-o", str(path),
                            BASE+name], check=True)
        if path.stat().st_size != stop-start:
            raise ValueError("Wrong chunk size")
        return path

    with ThreadPoolExecutor(max_workers=4) as pool:
        parts = list(pool.map(chunk, range(0, size, CHUNK)))
    assembling = DEST/(name+".assembled.part")
    with assembling.open("wb") as out:
        for part in parts:
            out.write(part.read_bytes())
    if checksum(assembling) != expected:
        raise ValueError(f"Invalid SHA-256 for {name}")
    assembling.replace(final)
    for part in parts:
        part.unlink()
    print("Verified", name, flush=True)


if __name__ == "__main__":
    DEST.mkdir(exist_ok=True, parents=True)
    for spec in FILES:
        fetch(*spec)
