#!/bin/sh
# Provision a private Python runtime and a read-only local SenseVoice model.
set -eu
umask 077
cd "$(dirname "$0")/.."
dir=$(python3 -B -c 'from processing.runtime import directory; print(directory())')
usage() { echo 'usage: sh scripts/install_local.sh [--sherpa|--funasr|--check]' >&2; exit 2; }
test "$#" -le 1 || usage
case "${1:-}" in
    ''|--sherpa) asr=sherpa ;;
    --funasr) asr=funasr ;;
    --check)
        python3 -B -m processing.runtime
        exec "$dir/bin/python" -I -B processing/offline.py --check ;;
    *) usage ;;
esac
install -d -m 700 "$(dirname "$dir")"
if [ ! -e "$dir" ]; then
    uv venv --no-project --python 3.10 "$dir"
fi
test -x "$dir/bin/python"
if [ "$asr" = funasr ]; then
    if [ "$(uname -s)" = Linux ]; then export UV_TORCH_BACKEND=cpu; fi
    uv pip install --python "$dir/bin/python" 'numpy==2.2.6' 'torch==2.8.0' \
        'torchaudio==2.8.0' 'funasr==1.4.29'
    python3 -B scripts/fetch_sensevoice.py --funasr
    src=.build/funasr
    dest="$dir/funasr"
    install -d -m 700 "$dest"
    set -- am.mvn chn_jpn_yue_eng_ko_spectok.bpe.model config.yaml configuration.json model.pt
else
    uv pip install --only-binary :all: --python "$dir/bin/python" \
        'sherpa-onnx==2.0.4' 'numpy==2.2.6'
    python3 -B scripts/fetch_sensevoice.py
    src=.build/sense
    dest="$dir"
    set -- tokens.txt model.int8.onnx
fi
for f in "$@"; do
    if ! cmp -s "$src/$f" "$dest/$f"; then
        install -m 400 "$src/$f" "$dest/$f"
    fi
done
# An installation failure must not select an unusable engine.
"$dir/bin/python" -I -B -c 'import sys; sys.path.insert(0, ".")
from processing import offline
offline.load(sys.argv[1])' "$asr"
python3 -B -m processing.runtime --asr "$asr"
