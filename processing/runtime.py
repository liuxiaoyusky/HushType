"""Select the local speech engine and text model without editing a signed app."""
import argparse
import json
import os
from pathlib import Path
import re
import sys
import tempfile

FILES = {
    "sherpa": ("model.int8.onnx", "tokens.txt"),
    "funasr": ("funasr/model.pt", "funasr/config.yaml", "funasr/configuration.json",
               "funasr/am.mvn", "funasr/chn_jpn_yue_eng_ko_spectok.bpe.model"),
}
DEFAULT = {"asr":"sherpa", "ollama_model":"qwen3.5:9b"}


def directory():
    base = "Library/Application Support/HushType" if sys.platform == "darwin" else ".local/share/hushtype"
    return Path.home()/base/"SenseVoiceSmall"


def validate(config):
    if not isinstance(config,dict) or config.keys() != DEFAULT.keys() or config["asr"] not in tuple(FILES):
        raise ValueError("Invalid speech.json. Choose sherpa or funasr.")
    name = config["ollama_model"]
    if (not isinstance(name,str) or len(name)>128 or "cloud" in name.lower()
            or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*(?::[a-zA-Z0-9][a-zA-Z0-9_.-]*)?", name)):
        raise ValueError("Use a local Ollama name[:tag] or off, without a host or URL.")
    return config


def read(folder):
    try:
        data = json.loads((folder/"speech.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return DEFAULT.copy()
    return validate(data)


def require_files(folder, asr):
    if not all((folder/f).is_file() and (folder/f).stat().st_size for f in FILES[asr]):
        raise ValueError(f"Missing {asr} files. Run sh scripts/install_local.sh --{asr} first.")


def configure(folder, asr, ollama_model):
    config = read(folder)
    if asr is not None:
        config["asr"] = asr
    if ollama_model is not None:
        config["ollama_model"] = ollama_model
    validate(config)
    require_files(folder, config["asr"])
    with tempfile.NamedTemporaryFile("w", dir=folder, delete=False) as tmp:
        json.dump(config, tmp)
    os.replace(tmp.name, folder/"speech.json")
    return config


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--asr", choices=FILES)
    parser.add_argument("--ollama-model", help="installed local name[:tag] or off")
    args = parser.parse_args()
    path = directory()
    try:
        if args.asr is not None or args.ollama_model is not None:
            settings = configure(path, args.asr, args.ollama_model)
        else:
            settings = read(path)
            require_files(path, settings["asr"])
    except (OSError,ValueError) as exc:
        parser.error(str(exc))
    print("ASR:", settings["asr"], " | Ollama:", settings["ollama_model"])
