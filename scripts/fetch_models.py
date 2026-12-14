"""Fetch pinned model snapshots directly on the GPU machine, verifying each file."""
import hashlib
import json
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REVISIONS = {"Qwen3-ASR-1.7B": "7278e1e70fe206f11671096ffdd38061171dd6e5",
             "Qwen3-4B-Instruct-2507": "cdbee75f17c01a7cc42f958dc650907174af0554"}

def fetch(entry):
    model, revision, meta = entry
    name = meta["rfilename"]
    dest = Path("models") / model / name
    dest.parent.mkdir(exist_ok=True, parents=True)
    pending = dest.with_suffix(dest.suffix + ".part")
    if not dest.exists():
        urls = [f"https://huggingface.co/Qwen/{model}/resolve/{revision}/{name}",
                f"https://www.modelscope.cn/models/Qwen/{model}/resolve/master/{name}"]
        for url in urls:
            args = ["curl", "-fsSL", "--connect-timeout", "12", "--speed-limit", "1024", "--speed-time", "45",
                    "--retry", "2", "-C", "-", "-o", str(pending), url]
            if subprocess.run(args).returncode == 0 and pending.stat().st_size == meta["size"]:
                break
    f = dest if dest.exists() else pending
    assert f.stat().st_size == meta["size"], name
    with f.open("rb") as stream:
        if "lfs" in meta:
            valid = hashlib.file_digest(stream, "sha256").hexdigest() == meta["lfs"]["sha256"]
        else:
            valid = hashlib.sha1(f"blob {meta['size']}\0".encode()+stream.read()).hexdigest() == meta["blobId"]
    if not valid:
        raise ValueError("checksum mismatch: "+str(f))
    if f == pending:
        pending.rename(dest)
    print("verified", dest, flush=True)

if __name__ == "__main__":
    files = []
    for model, revision in REVISIONS.items():
        metadata = json.loads(subprocess.check_output(["curl", "-fsSL", "--retry", "3",
            f"https://huggingface.co/api/models/Qwen/{model}/revision/{revision}?blobs=true"]))
        assert metadata["sha"] == revision
        for item in metadata["siblings"]:
            name = item["rfilename"]
            if "/" not in name and name.endswith((".json",".txt",".safetensors")):
                files.append((model, revision, item))
    with ThreadPoolExecutor(max_workers=5) as pool:
        list(pool.map(fetch, files))
