"""No model, network, personal settings or microphone required."""
import asyncio
import hashlib
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock, patch

from processing import offline, runtime
from scripts import fetch_sensevoice
from server import home


class ConfigurationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def test_old_install_and_explicit_switch(self):
        self.assertEqual(runtime.read(self.folder), {"asr":"sherpa", "ollama_model":"qwen3.5:9b"})
        for name in runtime.FILES["funasr"]:
            file = self.folder/name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b"x")
        runtime.configure(self.folder, "funasr", "qwen3:4b")
        runtime.configure(self.folder, None, "off")
        self.assertEqual(runtime.read(self.folder), {"asr":"funasr", "ollama_model":"off"})
        self.assertEqual((self.folder/"speech.json").stat().st_mode & 0o777, 0o600)
        with self.assertRaises(ValueError):
            runtime.configure(self.folder, "sherpa", None)
        self.assertEqual(runtime.read(self.folder)["asr"], "funasr")

    def test_settings_cannot_select_a_url_cloud_or_arbitrary_asr(self):
        for bad in [{"asr":"https://invalid.example"}, {"ollama_model":"model:cloud"},
                    {"ollama_model":"m:2b-cloud"}, {"ollama_model":"ollama.com/org/m:1"},
                    {"ollama_model":False}, {"ollama_url":"http://localhost:1234"},
                    {"ollama_model":"bad\n"}, [], {"asr":[]}, {"asr":"../../exec"}]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                if isinstance(bad, dict):
                    bad = {**runtime.DEFAULT, **bad}
                (self.folder/"speech.json").write_text(json.dumps(bad))
                runtime.read(self.folder)

    def test_missing_weights_do_not_call_fun_asr(self):
        fake = Mock()
        with patch.dict(sys.modules, funasr=fake), self.assertRaises(ValueError):
            offline.FunASR(self.folder)
        fake.AutoModel.assert_not_called()

    def test_corrupt_cached_chunk_can_be_retried_without_publishing_it(self):
        name = "model.pt"
        part = self.folder/"model.pt.0.part"
        part.write_bytes(b"bad")
        digest = hashlib.sha256(b"new").hexdigest()
        with patch.object(fetch_sensevoice.subprocess,"run") as download:
            with self.assertRaisesRegex(ValueError,"SHA-256"):
                fetch_sensevoice.fetch(name,3,digest,dest=self.folder)
            download.assert_not_called()
            self.assertFalse((self.folder/name).exists())
            self.assertFalse(part.exists())
            download.side_effect = lambda *args, **kwargs: part.write_bytes(b"new")
            with patch("builtins.print"):
                fetch_sensevoice.fetch(name,3,digest,dest=self.folder)
                fetch_sensevoice.fetch(name,3,digest,dest=self.folder)
            download.assert_called_once()
            self.assertEqual((self.folder/name).read_bytes(),b"new")

    def test_fun_asr_local_path_tags_and_cache_isolation(self):
        for name in runtime.FILES["funasr"]:
            file = self.folder/name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(b"x")
        fake = Mock()
        with patch.dict(sys.modules, funasr=fake):
            recognizer = offline.FunASR(self.folder)
        options = fake.AutoModel.call_args.kwargs
        self.assertEqual(options["model"], str(self.folder/"funasr"))
        self.assertTrue(options["disable_update"])
        self.assertFalse(options["trust_remote_code"])
        self.assertEqual(options["device"], "cpu")
        generate = fake.AutoModel.return_value.generate
        generate.side_effect = [
            [{"text":"<|yue|><|NEUTRAL|><|Speech|><|withitn|>听日唔好发。"}],
            [{"text":"<|en|><|NEUTRAL|><|Speech|><|withitn|>call Alice <|placeholder|>"}],
            [{"text":"<|nospeech|><|Event_UNK|><|woitn|>"}], []
        ]
        samples = object()
        self.assertEqual(recognizer.recognize(samples), ("听日唔好发。","yue"))
        self.assertEqual(recognizer.recognize(samples), ("call Alice <|placeholder|>","en"))
        self.assertEqual(recognizer.recognize(samples)[0],"")
        self.assertEqual(recognizer.recognize(samples)[0],"")
        self.assertIs(generate.call_args.kwargs["input"], samples)
        self.assertEqual(generate.call_args.kwargs["fs"], 16000)
        self.assertIsNot(generate.call_args_list[0].kwargs["cache"], generate.call_args_list[1].kwargs["cache"])


class OllamaTests(unittest.TestCase):
    def test_disabled_does_not_open_a_socket(self):
        with patch.object(runtime, "read", return_value={"ollama_model":"off"}), \
                patch.object(offline.http.client, "HTTPConnection") as connection:
            self.assertEqual(offline._chat("system","synthetic",20,2),"")
            connection.assert_not_called()

    def test_reject_remote_alias_before_sending_text(self):
        for metadata in [{"remote_host":"https://example.org","model_info":{"a":1}},
                         {"remote_model":"external","model_info":{"a":1}}, {}, [], None]:
            with self.subTest(metadata=metadata), patch.object(offline.http.client,"HTTPConnection") as connect:
                client = connect.return_value
                reply = client.getresponse.return_value
                reply.status = 200
                reply.read.return_value = json.dumps(metadata).encode()
                self.assertEqual(offline._chat("private-prompt","private-draft",20,2),"")
                self.assertEqual(client.request.call_count,1)
                self.assertEqual(client.request.call_args.args[1],"/api/show")
                self.assertNotIn("private",str(client.request.call_args))
                client.close.assert_called_once()

    def test_custom_tag_and_incomplete_output(self):
        with patch.object(runtime,"read",return_value={"ollama_model":"qwen3:4b"}), \
                patch.object(offline.http.client,"HTTPConnection") as connect:
            client = connect.return_value
            reply = client.getresponse.return_value
            reply.status = 200
            for extra in [{"done":False},{"done_reason":"length"},{"error":"failed"},{}]:
                reply.read.side_effect = [b'{"model_info":{"arch":"qwen3"}}',
                    json.dumps({"done":True,"message":{"content":"ok"},**extra}).encode()]
                self.assertEqual(offline._chat("system","synthetic",10,2), "" if extra else "ok")
                self.assertEqual(json.loads(client.request.call_args.args[2])["model"],"qwen3:4b")
                self.assertEqual(client.request.call_args.args[1],"/api/chat")


class HomeWorkerTests(unittest.IsolatedAsyncioTestCase):
    @staticmethod
    def child():
        child = Mock(returncode=None, stdout=asyncio.StreamReader())
        child.wait = AsyncMock(return_value=0)
        child.stdin.drain = AsyncMock()
        return child

    async def test_one_warm_process_framed_drafts_and_cleanup(self):
        child = self.child()
        child.stdout.feed_data(struct.pack("!II",0,1)+b"A"+struct.pack("!I",1)+b"B")
        with patch.object(home.asyncio,"create_subprocess_exec",AsyncMock(return_value=child)) as launch:
            worker = home.Worker()
            lifetime = worker.lifetime(None)
            await anext(lifetime)
            self.assertEqual(await worker(b"aa"),"A")
            self.assertEqual(await worker(b"bb"),"B")
            await lifetime.aclose()
            launch.assert_awaited_once()
            self.assertIn("--worker", launch.call_args.args)
            self.assertNotIn("aa", launch.call_args.args)
            child.kill.assert_called_once()
            child.wait.assert_awaited_once()

    async def test_cancel_rewarms_before_next_device_and_discards_late_output(self):
        first, second = self.child(), self.child()
        first.stdout.feed_data(struct.pack("!I",0))
        with patch.object(home.asyncio,"create_subprocess_exec",AsyncMock(side_effect=[first,second])):
            worker = home.Worker()
            lifetime = worker.lifetime(None)
            await anext(lifetime)
            self.addAsyncCleanup(lifetime.aclose)
            self.assertTrue(worker.ready.is_set())
            pending = asyncio.create_task(worker(b"aa"))
            for _ in range(8):
                if first.stdin.drain.await_count == 2:
                    break
                await asyncio.sleep(0)
            self.assertEqual(first.stdin.drain.await_count,2)
            pending.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await pending
            first.kill.assert_called_once()
            self.assertFalse(worker.ready.is_set())
            first.stdout.feed_data(struct.pack("!I",3)+b"old")
            second.stdout.feed_data(struct.pack("!II",0,3)+b"new")
            await asyncio.wait_for(worker.ready.wait(),1)
            self.assertEqual(await worker(b"bb"),"new")
            await lifetime.aclose()
            self.assertFalse(worker.ready.is_set())
            second.kill.assert_called_once()

    async def test_bad_warmup_or_oversized_frame_fails_closed(self):
        for size in [262145,1]:
            with self.subTest(size=size):
                child = self.child()
                child.stdout.feed_data(struct.pack("!I",size)+b"X")
                with patch.object(home.asyncio,"create_subprocess_exec",AsyncMock(return_value=child)):
                    worker = home.Worker()
                    with self.assertRaises(ValueError):
                        await anext(worker.lifetime(None))
                    child.kill.assert_called_once()
                    self.assertFalse(worker.ready.is_set())
