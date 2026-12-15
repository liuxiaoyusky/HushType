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

    async def captions(self):
        with patch.object(gateway, "ready", AsyncMock(return_value=True)):
            ws = await self.client.ws_connect("/v1/dictate", headers=self.admin)
            self.assertTrue((await ws.receive_json()).get("draftContext"))
        await ws.send_json({"type":"start", "preview":True, "captions":True})
        return ws

    async def test_live_caption_then_raw_transcript_then_one_final(self):
        editing = asyncio.Event()
        async def tidy(_, text, lang, **kwargs):
            self.assertEqual(kwargs.get("context"), "关于 HushType")
            await editing.wait()
            return "HushType 周四见。"
        with patch.object(engine, "recognize", AsyncMock(side_effect=[
            ("hush type 周三", "zh"), ("hush type 周三，不对，周四见", "zh")
        ])), patch.object(engine, "tidy", tidy):
            ws = await self.captions()
            await ws.send_json({"type":"context","text":"关于 HushType"})
            await ws.send_bytes(b"\x01\x02"*12000)
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"partial","text":"HushType 周三"})
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(timeout=1),
                             {"type":"transcript","text":"HushType 周三，不对，周四见"})
            editing.set()
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"final","text":"HushType 周四见。"})
            self.assertEqual((await ws.receive()).type, WSMsgType.CLOSE)

    async def test_subsecond_speech_does_not_need_a_live_frame(self):
        with patch.object(engine, "recognize", AsyncMock(return_value=("原稿", "zh"))), \
             patch.object(engine, "tidy", AsyncMock(return_value="定稿。")):
            ws = await self.captions()
            await ws.send_bytes(b"\x01\x02"*4000)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"transcript","text":"原稿"})
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"final","text":"定稿。"})
            await ws.close()

    async def test_draft_is_bounded_consumed_once_and_never_reused(self):
        before = list(self.root.iterdir())
        for initial, expected in [("HushType", "HushType"), (None, "hush type"),
                                  ("a"*81, "hush type"), ("a\nHushType", "hush type"),
                                  ({"text":"HushType"}, "hush type")]:
            with patch.object(engine, "recognize", AsyncMock(return_value=("hush type", "en"))), \
                 patch.object(engine, "tidy", AsyncMock(return_value="Done.")) as edit:
                ws = await self.captions()
                if initial is not None:
                    await ws.send_json({"type":"context","text":initial})
                    await ws.send_json({"type":"context","text":"HUSHType"})
                await ws.send_bytes(b"\x01\x02"*4000)
                await ws.send_json({"type":"finish"})
                self.assertEqual(await ws.receive_json(timeout=1), {"type":"transcript","text":expected})
                self.assertEqual((await ws.receive_json(timeout=1))["type"], "final")
                self.assertEqual(edit.call_args.kwargs.get("context",""), "HushType" if initial=="HushType" else "")
                await ws.close()
        self.assertEqual(before, list(self.root.iterdir()))

    async def test_caption_cancel_during_edit_cannot_deliver_final(self):
        cancelled = asyncio.Event()
        async def slow(*args, **kwargs):
            try:
                await asyncio.sleep(5)
            finally:
                cancelled.set()
        with patch.object(engine,"recognize",AsyncMock(return_value=("raw","en"))), \
             patch.object(engine,"tidy",slow):
            ws = await self.captions()
            await ws.send_bytes(b"\x01\x02"*4000)
            await ws.send_json({"type":"finish"})
            self.assertEqual((await ws.receive_json(timeout=1))["type"], "transcript")
            await ws.send_json({"type":"cancel"})
            self.assertEqual((await ws.receive()).type, WSMsgType.CLOSE)
            await asyncio.wait_for(cancelled.wait(), 1)

    async def test_caption_window_survives_a_cut_and_late_context_is_ignored(self):
        cut_done = asyncio.Event()
        windows = []
        async def recognize(_, pcm, timeout=24):
            if timeout == 3:
                windows.append(pcm)
                return "hush type", "en"
            cut_done.set()
            return "spoken", "en"

        packets = [bytes([i])*engine.BPS for i in range(1, 26)]
        with patch.object(engine, "recognize", recognize), \
             patch.object(engine, "cut", return_value=22*engine.BPS), \
             patch.object(engine, "tidy", AsyncMock(return_value="Done.")) as edit:
            ws = await self.captions()
            await ws.send_bytes(packets[0])
            self.assertEqual((await ws.receive_json(timeout=1))["type"], "partial")
            for packet in packets[1:-1]:
                await ws.send_bytes(packet)
            await asyncio.wait_for(cut_done.wait(), 1)
            await ws.send_json({"type":"context","text":"HushType"})
            await asyncio.sleep(0.75)
            await ws.send_bytes(packets[-1])
            self.assertEqual(await ws.receive_json(timeout=1), {"type":"partial","text":"hush type"})
            self.assertEqual(windows[-1], b"".join(packets[-8:]))
            await ws.send_json({"type":"finish"})
            self.assertEqual((await ws.receive_json(timeout=1))["type"], "transcript")
            self.assertEqual((await ws.receive_json(timeout=1))["type"], "final")
            self.assertNotIn("context", edit.call_args.kwargs)
            await ws.close()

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
