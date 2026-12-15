#!/bin/sh
# Stage a relocatable arm64 interpreter in the unsigned Release app before signing.
set -eu
app="${1:?Pass the unsigned .app path}"
test -f "$app/Contents/Resources/processing/offline.py"
test "$(uname -m)" = arm64
python="$(uv python find --managed-python 3.12)"
base="$(dirname "$python")/.."
dest="$app/Contents/Resources/runtime"
test ! -e "$dest"
mkdir -p "$dest/bin" "$dest/lib"
cp "$base/bin/python3.12" "$dest/bin/"
cp "$base/lib/libpython3.12.dylib" "$dest/lib/"
stdlib="$dest/lib/python3.12"
mkdir -p "$stdlib"
rsync -a --exclude __pycache__ --exclude site-packages --exclude 'config-*' --exclude '_tkinter.*' \
    --exclude 'idlelib/' --exclude 'tkinter/' --exclude '*.pyc' "$base/lib/python3.12/" "$stdlib/"
uv pip install --no-cache --no-compile-bytecode --only-binary :all: --python "$base/bin/python3.12" \
    --target "$stdlib/site-packages" 'sherpa-onnx==2.0.4' 'numpy==2.2.6'
# Console entry points embed build-machine paths and are never used by the worker.
python3 - "$stdlib/site-packages" <<'PY'
import pathlib, shutil, sys
path = pathlib.Path(sys.argv[1])
if (path/'bin').is_dir():
    shutil.rmtree(path/'bin')
for item in path.rglob('*.pyc'):
    item.unlink()
PY
"$dest/bin/python3.12" -I -B -c 'import sys, pathlib, numpy, sherpa_onnx; assert pathlib.Path(sys.executable).parent.parent == pathlib.Path(sys.prefix)'
