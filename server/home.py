"""Invitation-only CPU server for macOS and Linux. Never binds a LAN or public IP."""
import asyncio
import json
import logging
import os
from pathlib import Path
import struct

from aiohttp import web
from processing import runtime
from . import access, gateway, identity

RUNTIME = runtime.directory()
ROOT = Path(__file__).resolve().parents[1]


class Worker:
    """The gateway admits one local session. Never reuse a pipe after cancellation."""

    def __init__(self):
        self.process = None
        self.ready = asyncio.Event()
        self.recovery = None

    async def close(self):
        self.ready.clear()
        child, self.process = self.process, None
        if child and child.returncode is None:
            try:
                child.kill()
            except ProcessLookupError:
                pass
            await child.wait()

    async def warmup(self):
        # Loading PyTorch can take longer than a client's entire post-recording budget.
        self.process = await asyncio.create_subprocess_exec(
            str(RUNTIME/"bin/python"), "-I", "-B", str(ROOT/"processing/offline.py"), "--worker", "--home",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
            env={"HOME":str(Path.home()), "LANG":"en_US.UTF-8", "PATH":"/usr/bin:/bin"})
        if await asyncio.wait_for(self.exchange(b""), 120):
            raise ValueError("Invalid worker warmup")
        self.ready.set()

    async def recover(self):
        try:
            await self.warmup()
        except Exception:
            await self.close()
            print("CPU worker unavailable. Check the speech runtime and restart server.home.", flush=True)

    async def exchange(self, pcm):
        child = self.process
        child.stdin.write(struct.pack("!I",len(pcm)))
        child.stdin.write(pcm)
        await child.stdin.drain()
        size, = struct.unpack("!I",await child.stdout.readexactly(4))
        if size > 262144:
            raise ValueError("Invalid worker frame")
        return (await child.stdout.readexactly(size)).decode("utf-8")

    async def __call__(self, pcm):
        try:
            return await asyncio.wait_for(self.exchange(pcm), 28)
        except BaseException:
            await self.close()
            self.recovery = asyncio.create_task(self.recover())
            raise

    async def lifetime(self, app):
        try:
            await self.warmup()
            yield
        finally:
            if self.recovery:
                self.recovery.cancel()
                await asyncio.gather(self.recovery, return_exceptions=True)
            await self.close()


def apps(folder):
    config = json.loads((folder/"identity.json").read_text())
    if config["mode"] != "invite":
        raise ValueError("Home CPU sharing requires invitation mode")
    if not (RUNTIME/"bin/python").is_file():
        raise ValueError("Run sh scripts/install_local.sh first")
    runtime.require_files(RUNTIME, runtime.read(RUNTIME)["asr"])
    if not (ROOT/".build/vendor/opencc").is_dir():
        raise ValueError("Install OpenCC in .build/vendor before starting")
    db = folder/"state/members.db"
    store = access.Store(db, config)
    worker = Worker()
    voice = gateway.create_app(members=access.Reader(db), local=worker, local_ready=worker.ready)
    voice.cleanup_ctx.append(worker.lifetime)
    return voice, identity.create_app(config, store)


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
