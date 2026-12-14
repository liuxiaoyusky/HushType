"""Private WSS endpoint. No request bodies, headers or exception details in logs."""
import asyncio
import hashlib
import hmac
import json
import logging
import os
from pathlib import Path
import re
import secrets
import ssl
import time

from aiohttp import web, ClientSession, ClientTimeout, WSMsgType
from . import engine

BASE = Path("/private")
log = logging.getLogger("hush")


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


class Devices:
    def __init__(self, folder):
        self.folder = folder
        self.admin = (folder / "admin.sha256").read_text().strip()
        self.pending = None

    def role(self, header):
        if not re.fullmatch(r"Bearer [a-f0-9]{64}", header):
            return None
        value = digest(header[7:])
        if hmac.compare_digest(self.admin, value):
            return "admin"
        if (self.folder / ("device-" + value)).is_file():
            return "phone"
        return None

    def invite(self):
        code = f"{secrets.randbelow(10**8):08d}"
        self.pending = [digest(code), time.monotonic()+180, 5]
        return code

    def consume(self, code):
        if not self.pending or self.pending[1] < time.monotonic() or self.pending[2] <= 0:
            return None
        self.pending[2] -= 1
        if not isinstance(code, str) or not hmac.compare_digest(self.pending[0], digest(code)):
            return None
        self.pending = None
        token = secrets.token_hex(32)
        (self.folder / ("device-" + digest(token))).touch(mode=0o600, exist_ok=False)
        return token


async def ready(http):
    async def check(host):
        try:
            async with http.get(f"http://{host}:8000/health", timeout=1.5) as response:
                return response.status == 200
        except Exception:
            return False
    return all(await asyncio.gather(check("asr"), check("editor")))


async def preheat(warmed):
    # Compile the speech kernels before a user's first utterance. A short
    # generated waveform needs no sample file and contains no personal data.
    import math
    import struct
    tone = b"".join(struct.pack("<h", int(1400*math.sin(0.087*i))) for i in range(16000))
    async with ClientSession(trust_env=False) as http:
        while True:
            if not await ready(http):
                warmed.clear()
            elif not warmed.is_set():
                try:
                    await engine.recognize(http, tone, timeout=210)
                    await engine.tidy(http, "我想说，今天下雨了，所以出门记得带伞。", "zh")
                    warmed.set()
                    log.info("models_ready")
                except Exception:
                    log.warning("warmup_pending")
            await asyncio.sleep(8)


async def session(ws, http):
    if not await ready(http):
        await ws.send_json({"type":"error","code":"unavailable"})
        return
    await ws.send_json({"type":"ready"})
    buf = bytearray()
    tasks = []
    total = 0
    started = False
    try:
        while True:
            msg = await ws.receive(timeout=20)
            if msg.type == WSMsgType.BINARY and started:
                if not msg.data or len(msg.data) % 2:
                    break
                total += len(msg.data)
                if total > engine.BPS * engine.MAX_SECONDS:
                    await ws.send_json({"type":"error","code":"duration"})
                    return
                buf.extend(msg.data)
                if len(buf) >= 24*engine.BPS:
                    end = engine.cut(buf)
                    tasks.append(asyncio.create_task(engine.recognize(http, bytes(buf[:end]))))
                    del buf[:end]
                continue
            if msg.type != WSMsgType.TEXT:
                break
            op = json.loads(msg.data).get("type")
            if op == "start" and not started:
                started = True
            elif op == "cancel":
                return
            elif op == "finish" and started:
                began = time.monotonic()
                if buf:
                    tasks.append(asyncio.create_task(engine.recognize(http, bytes(buf))))
                    buf.clear()
                processing = asyncio.create_task(engine.assemble(http, tasks))
                # During inference the client can still cancel the in-flight job.
                watch = asyncio.create_task(ws.receive())
                try:
                    await asyncio.wait([processing, watch], return_when=asyncio.FIRST_COMPLETED)
                    if watch.done():
                        processing.cancel()
                        await asyncio.gather(processing, return_exceptions=True)
                        return
                    text = await processing
                    await ws.send_json({"type":"final","text":text})
                    log.info("finish_ms=%d", (time.monotonic() - began)*1000)
                finally:
                    processing.cancel()
                    watch.cancel()
                    await asyncio.gather(processing, watch, return_exceptions=True)
                return
            else:
                break
    finally:
        buf.clear()
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


def create_app(folder=BASE, warmup=False):
    devices = Devices(folder)
    limit = asyncio.Semaphore(3)
    app = web.Application(client_max_size=2048)
    headers = {"Cache-Control":"no-store"}
    warmed = asyncio.Event()
    if warmup:
        async def lifespan(_):
            task = asyncio.create_task(preheat(warmed))
            yield
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        app.cleanup_ctx.append(lifespan)
    else:
        warmed.set()
    def role(request):
        return devices.role(request.headers.get("Authorization",""))

    async def status(request):
        if not role(request):
            raise web.HTTPUnauthorized()
        async with ClientSession(trust_env=False) as http:
            return web.json_response({"ready":warmed.is_set() and await ready(http)},headers=headers)

    async def invite(request):
        if role(request) != "admin":
            raise web.HTTPUnauthorized()
        return web.json_response({"code":devices.invite()},headers=headers)

    async def enroll(request):
        try:
            token = devices.consume((await request.json()).get("code"))
        except (ValueError,AttributeError):
            token = None
        if not token:
            raise web.HTTPUnauthorized()
        return web.json_response({"token":token},headers=headers)

    async def dictate(request):
        if not role(request) or request.headers.get("Origin"):
            raise web.HTTPUnauthorized()
        if limit.locked() or not warmed.is_set():
            raise web.HTTPServiceUnavailable()
        async with limit:
            ws = web.WebSocketResponse(max_msg_size=65536, compress=False, heartbeat=15)
            await ws.prepare(request)
            try:
                async with ClientSession(trust_env=False,timeout=ClientTimeout(total=30)) as http:
                    await asyncio.wait_for(session(ws,http),timeout=engine.MAX_SECONDS+40)
            except (ConnectionError, asyncio.TimeoutError):
                log.info("connection_interrupted")
            except Exception:
                log.warning("session_failed")
                if not ws.closed:
                    try:
                        await ws.send_json({"type":"error","code":"failed"})
                    except ConnectionError:
                        pass
            finally:
                await ws.close()
            return ws

    app.add_routes([web.get("/v1/dictate",dictate),web.get("/v1/status",status),
                    web.post("/v1/invite",invite),web.post("/v1/pair",enroll)])
    return app


if __name__ == "__main__":
    os.umask(0o077)
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    logging.getLogger("aiohttp").disabled = True
    logging.getLogger("aiohttp.server").disabled = True
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.load_cert_chain(BASE/"server.crt",BASE/"server.key")
    web.run_app(create_app(warmup=True),host="0.0.0.0",port=47351,ssl_context=context,
                print=None,access_log=None,handler_cancellation=True)
