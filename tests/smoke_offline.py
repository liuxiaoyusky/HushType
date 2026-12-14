"""Verify the signed Mac bundle's offline worker, without an audio input device."""
import os
from pathlib import Path
import struct
import subprocess
import time
from fixtures import KINDS, check, sample

PYTHON = Path.home()/"Library/Application Support/HushType/SenseVoiceSmall/bin/python"
APP = Path(os.environ.get("HUSH_APP", Path.home()/"Applications/轻声.app"))
SCRIPT = APP/"Contents/Resources/processing/offline.py"
with subprocess.Popen([PYTHON,"-I","-B",SCRIPT,"--worker"],stdin=subprocess.PIPE,stdout=subprocess.PIPE) as p:
    for name in KINDS:
        pcm = sample(name)
        t=time.monotonic()
        p.stdin.write(struct.pack("!I",len(pcm))+pcm)
        p.stdin.flush()
        n, = struct.unpack("!I",p.stdout.read(4))
        assert n < 65536
        check(name,p.stdout.read(n).decode())
        print(name,"speech",round(len(pcm)/32000,2),"tail",round(time.monotonic()-t,3),"passed",flush=True)
    p.stdin.close()
    assert p.wait(timeout=20)==0
