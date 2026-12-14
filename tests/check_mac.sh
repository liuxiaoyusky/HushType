#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
case "${1-}" in
  stream)
    xcrun swiftc -swift-version 5 -parse-as-library Shared/DictationSession.swift tests/MacStreamProbe.swift -o .build/StreamProbe
    exec "${HUSH_TEST_PYTHON:-.build/test/bin/python}" -B tests/check_stream.py ;;
  access)
    xcrun swiftc -swift-version 5 -parse-as-library Shared/MemberAccess.swift tests/MacAccessProbe.swift -o .build/AccessProbe
    exec .build/AccessProbe ;;
  dictionary)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/HistoryArchive.swift Mac/PersonalDictionary.swift tests/MacDictionaryProbe.swift -o .build/DictionaryProbe
    exec .build/DictionaryProbe ;;
  history)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/HistoryArchive.swift tests/MacHistoryProbe.swift -o .build/HistoryProbe
    exec .build/HistoryProbe ;;
  shortcuts)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/GlobalShortcuts.swift tests/MacShortcutProbe.swift -o .build/ShortcutProbe
    exec .build/ShortcutProbe ;;
  hud)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/RecordingHUD.swift tests/MacHUDProbe.swift -o .build/HUDProbe
    shift
    exec .build/HUDProbe "$@" ;;
  input)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/InputTarget.swift Mac/TemporaryPaste.swift tests/MacInputProbe.swift -o .build/InputProbe
    exec .build/InputProbe ;;
  paste)
    xcrun swiftc -swift-version 5 -parse-as-library Mac/TemporaryPaste.swift tests/MacTemporaryPasteProbe.swift -o .build/TempProbe
    exec .build/TempProbe ;;
  offline)
    bundle="${HUSH_APP:-$HOME/Applications/轻声.app}"
    test -d "$bundle/Contents/Resources/processing"
    probe="$(mktemp -d "$PWD/.build/fallback.XXXXXXXX")"
    cleanup_probe() {
      rm -f "$probe/processing" "$probe/vendor" "$probe/verify"
      rmdir "$probe"
    }
    trap cleanup_probe EXIT
    for dir in processing vendor; do ln -s "$bundle/Contents/Resources/$dir" "$probe/$dir"; done
    xcrun swiftc -swift-version 5 -parse-as-library Shared/DictationSession.swift Shared/PCMRecorder.swift Mac/LocalSpeech.swift \
      tests/MacFallbackProbe.swift -o "$probe/verify"
    python3 - "$probe/verify" <<'PY'
import os
import socket
import subprocess
import sys

# Accept the TCP handshake on this Mac, but never acknowledge WebSocket setup.
with socket.socket() as stalled:
    stalled.bind(("127.0.0.1",0))
    stalled.listen(1)
    env = dict(os.environ, HUSH_STALLED_LOOPBACK_PORT=str(stalled.getsockname()[1]))
    sys.exit(subprocess.run([sys.argv[1]], env=env, timeout=180).returncode)
PY
    ;;
  *) echo 'usage: sh tests/check_mac.sh input|offline|hud|shortcuts|history|dictionary|paste|access|stream' >&2; exit 2 ;;
esac
