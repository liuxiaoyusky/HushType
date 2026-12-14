"""Optional invitation-only CPU server for a home Mac. Never binds a LAN or public IP."""
import asyncio
import json
import logging
import os
from pathlib import Path

from aiohttp import web
from . import access, gateway, identity

RUNTIME = Path.home()/"Library/Application Support/HushType/SenseVoiceSmall"
ROOT = Path(__file__).resolve().parents[1]


async def transcribe(pcm):
    # One isolated worker per utterance. Cancellation also kills the CPU job.
    process = await asyncio.create_subprocess_exec(
        str(RUNTIME/"bin/python"), "-I", "-B", str(ROOT/"processing/offline.py"),
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        env={"HOME":str(Path.home()), "LANG":"en_US.UTF-8", "PATH":"/usr/bin:/bin"})
    try:
        out, _ = await asyncio.wait_for(process.communicate(pcm), 28)
        if process.returncode or len(out) > 262144:
            raise ValueError()
        return out.decode("utf-8")
    finally:
        if process.returncode is None:
            process.kill()
            await process.wait()


def apps(folder):
    config = json.loads((folder/"identity.json").read_text())
    if config["mode"] != "invite":
        raise ValueError("Home CPU sharing requires invitation mode")
    if not all((RUNTIME/name).is_file() for name in ("bin/python","model.int8.onnx","tokens.txt")):
        raise ValueError("Run sh scripts/install_local.sh first")
    if not (ROOT/".build/vendor/opencc").is_dir():
        raise ValueError("Install OpenCC in .build/vendor before starting")
    db = folder/"state/members.db"
    store = access.Store(db, config)
    return (gateway.create_app(members=access.Reader(db), local=transcribe),
            identity.create_app(config, store))


async def main():
    runners = []
    try:
        for app, port in zip(apps(access.ROOT), (47352, 47353)):
            runner = web.AppRunner(app, access_log=None, handler_cancellation=True)
            await runner.setup()
            runners.append(runner)
            await web.TCPSite(runner, "127.0.0.1", port).start()
        print("Home dictation ready on loopback only. Press Ctrl-C to stop.", flush=True)
        await asyncio.Event().wait()
    finally:
        for runner in runners:
            await runner.cleanup()


if __name__ == "__main__":
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
