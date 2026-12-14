import asyncio
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

from aiohttp import WSServerHandshakeError, WSMsgType
from aiohttp.test_utils import AioHTTPTestCase
from server import gateway, engine


class GatewayTests(AioHTTPTestCase):
    async def get_application(self):
        self.work = tempfile.TemporaryDirectory()
        self.addCleanup(self.work.cleanup)
        self.root = Path(self.work.name)
        token = "a"*64
        self.admin = {"Authorization": "Bearer "+token}
        (self.root/"admin.sha256").write_text(hashlib.sha256(token.encode()).hexdigest())
        return gateway.create_app(self.root)

    async def test_private_pair_and_replay(self):
        self.assertEqual((await self.client.get("/v1/status")).status, 401)
        with self.assertRaises(WSServerHandshakeError):
            await self.client.ws_connect("/v1/dictate")
        with self.assertRaises(WSServerHandshakeError):
            await self.client.ws_connect("/v1/dictate",headers=self.admin,origin="https://example.org")
        response = await self.client.post("/v1/invite",headers=self.admin)
        code = (await response.json())["code"]
        self.assertEqual(len(code),8)
        response = await self.client.post("/v1/pair",json={"code":code})
        device = (await response.json())["token"]
        self.assertEqual((await self.client.post("/v1/pair",json={"code":code})).status,401)
        phone = {"Authorization":"Bearer "+device}
        self.assertEqual((await self.client.post("/v1/invite",headers=phone)).status,401)
        with patch.object(gateway,"ready",AsyncMock(return_value=True)):
            self.assertTrue((await (await self.client.get("/v1/status",headers=phone)).json())["ready"])
        self.assertNotIn(device, "".join(p.read_text() for p in self.root.iterdir()))

    async def test_timeout_and_attempts(self):
        d = gateway.Devices(self.root)
        code = d.invite()
        for _ in range(5):
            self.assertIsNone(d.consume("invalid"))
        self.assertIsNone(d.consume(code))
        code = d.invite()
        with patch.object(gateway.time,"monotonic",return_value=1e15):
            self.assertIsNone(d.consume(code))

    async def connect(self):
        with patch.object(gateway,"ready",AsyncMock(return_value=True)):
            ws = await self.client.ws_connect("/v1/dictate",headers=self.admin)
            self.assertEqual((await ws.receive_json())["type"],"ready")
        await ws.send_json({"type":"start"})
        return ws

    async def test_final_no_history(self):
        before = list(self.root.iterdir())
        with patch.object(engine,"recognize",AsyncMock(return_value=("保持原话。","zh"))) as mock:
            ws = await self.connect()
            await ws.send_bytes(b"\x01\x02"*800)
            await ws.send_bytes(b"\x00\x01"*120)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(),{"type":"final","text":"保持原话。"})
            self.assertEqual(mock.call_args.args[1],b"\x01\x02"*800+b"\x00\x01"*120)
            await ws.close()
        self.assertEqual(before,list(self.root.iterdir()))

    async def test_list_is_one_final_result(self):
        raw = "第一，整理合同。第二，确认预算。"
        with patch.object(engine,"recognize",AsyncMock(return_value=(raw,"zh"))):
            ws = await self.connect()
            await ws.send_bytes(b"\x01\x02"*800)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(),{"type":"final","text":"1. 整理合同。\n2. 确认预算。"})
            self.assertEqual((await ws.receive()).type,WSMsgType.CLOSE)

    async def test_cancel(self):
        with patch.object(engine,"recognize",AsyncMock()) as mock:
            ws = await self.connect()
            await ws.send_bytes(b"\x00\x02"*8000)
            await ws.send_json({"type":"cancel"})
            self.assertEqual((await ws.receive()).type,WSMsgType.CLOSE)
            mock.assert_not_awaited()

    async def test_preview_is_provisional_and_optional(self):
        with patch.object(gateway, "ready", AsyncMock(return_value=True)), \
             patch.object(engine, "recognize", AsyncMock(side_effect=[("temporary","en"),("final","en")])), \
             patch.object(engine, "tidy", AsyncMock(return_value="Finished.")) as edit:
            ws = await self.client.ws_connect("/v1/dictate", headers=self.admin)
            self.assertEqual((await ws.receive_json())["type"], "ready")
            await ws.send_json({"type":"start", "preview":True})
            for _ in range(3):
                await ws.send_bytes(b"\x01\x02"*16000)
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"partial","text":"temporary"})
            edit.assert_not_awaited()
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"final","text":"Finished."})
            edit.assert_awaited_once()
            await ws.close()
        with patch.object(engine, "recognize", AsyncMock()) as recognize:
            ws = await self.connect()
            for _ in range(5):
                await ws.send_bytes(b"\x01\x02"*16000)
            await ws.send_json({"type":"cancel"})
            await ws.receive()
            recognize.assert_not_called()

    async def test_slow_preview_does_not_queue_or_delay_finish(self):
        running, cancelled = asyncio.Event(), asyncio.Event()
        async def recognize(_, pcm, **kwargs):
            if running.is_set():
                return "Done.", "en"
            running.set()
            try:
                await asyncio.sleep(5)
            finally:
                cancelled.set()
        with patch.object(gateway, "ready", AsyncMock(return_value=True)), \
             patch.object(engine, "recognize", recognize), patch.object(engine, "tidy", AsyncMock(return_value="Done.")):
            ws = await self.client.ws_connect("/v1/dictate", headers=self.admin)
            await ws.receive_json()
            await ws.send_json({"type":"start", "preview":True})
            for _ in range(10):
                await ws.send_bytes(b"\x01\x02"*16000)
            await asyncio.wait_for(running.wait(), 1)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"final","text":"Done."})
            self.assertTrue(cancelled.is_set())
            await ws.close()

    async def test_long_audio_is_processed_before_stop(self):
        started = asyncio.Event()
        async def transcribe(_, pcm):
            started.set()
            return ("first." if len(pcm)>10*engine.BPS else "second.", "en")
        with patch.object(engine,"recognize",transcribe):
            ws = await self.connect()
            for _ in range(24):
                await ws.send_bytes(b"\x00\x01"*16000)
            await asyncio.wait_for(started.wait(),2)
            await ws.send_json({"type":"finish"})
            self.assertEqual((await ws.receive_json())["text"],"first. second.")
            await ws.close()

    async def test_no_delivery_after_inference_cancel(self):
        event, stopped = asyncio.Event(), asyncio.Event()
        async def hold(_, pcm):
            try:
                event.set()
                await asyncio.sleep(12)
            finally:
                stopped.set()
        with patch.object(engine,"recognize",hold):
            ws = await self.connect()
            await ws.send_bytes(b"\x00\x02"*16000)
            await ws.send_json({"type":"finish"})
            await asyncio.wait_for(event.wait(),1)
            await ws.send_json({"type":"cancel"})
            self.assertEqual((await ws.receive()).type,WSMsgType.CLOSE)
            await asyncio.wait_for(stopped.wait(),1)

    async def test_model_down(self):
        with patch.object(gateway,"ready",AsyncMock(return_value=False)):
            ws = await self.client.ws_connect("/v1/dictate",headers=self.admin)
            self.assertEqual((await ws.receive_json())["code"],"unavailable")
            await ws.close()

    async def test_cancel_during_edit(self):
        editing, stopped = asyncio.Event(), asyncio.Event()
        async def hold(*args):
            try:
                editing.set()
                await asyncio.Event().wait()
            finally:
                stopped.set()
        with patch.object(engine, "recognize", AsyncMock(return_value=("我想说，明天见。", "zh"))), \
             patch.object(engine, "chat", hold):
            ws = await self.connect()
            await ws.send_bytes(b"\x00\x02"*16000)
            await ws.send_json({"type":"finish"})
            await asyncio.wait_for(editing.wait(), 1)
            await ws.send_json({"type":"cancel"})
            self.assertEqual((await ws.receive()).type, WSMsgType.CLOSE)
            await asyncio.wait_for(stopped.wait(), 1)

    async def test_edit_failure_preserves_original(self):
        with patch.object(engine,"chat",side_effect=TimeoutError()):
            self.assertEqual(await engine.tidy(None,"我听日唔得闲", "yue"),"我聽日唔得閒。")
        self.assertEqual(engine.split_result("language Cantonese<asr_text>我聽日"),("我聽日","yue"))
        self.assertEqual(await engine.recognize(None,bytes(32000)),("", "auto"))
