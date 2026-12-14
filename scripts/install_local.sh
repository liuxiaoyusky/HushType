#!/bin/sh
# Provision a private Python runtime and a read-only local SenseVoice model.
set -eu
umask 077
cd "$(dirname "$0")/.."
python3 -B scripts/fetch_sensevoice.py
root="$HOME/Library/Application Support/HushType"
dir="$root/SenseVoiceSmall"
install -d -m 700 "$root"
if [ ! -e "$dir" ]; then
    uv venv --no-project --python 3.10 "$dir"
fi
test -x "$dir/bin/python"
uv pip install --no-cache --only-binary :all: --python "$dir/bin/python" \
    'sherpa-onnx==2.0.4' 'numpy==2.2.6'
for f in tokens.txt model.int8.onnx; do
    if ! cmp -s ".build/sense/$f" "$dir/$f"; then
        install -m 400 ".build/sense/$f" "$dir/$f"
    fi
done
"$dir/bin/python" -I -B -c 'import sherpa_onnx, numpy; print("SenseVoice runtime ready")'
