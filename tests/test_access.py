"""Synthetic identities only. No production accounts, model calls or credentials."""
import asyncio
import base64
import hashlib
from pathlib import Path
import secrets
import tempfile
import time
import unittest
from unittest.mock import AsyncMock, patch
from urllib.parse import parse_qs, urlsplit

from aiohttp import WSServerHandshakeError, WSMsgType
from aiohttp.test_utils import AioHTTPTestCase
from server import access, gateway, identity


def challenge(proof):
    return base64.urlsafe_b64encode(hashlib.sha256(proof.encode()).digest()).decode().rstrip("=")


class LoginFlow(AioHTTPTestCase):
    mode = "feishu"

    async def get_application(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        self.config = {"origin": "https://voice.example.org", "mode": self.mode}
        if self.mode in ("feishu", "feishu-pilot"):
            self.config.update(app_id="cli_test", tenant_key="our-tenant", app_secret=secrets.token_hex(24))
        if self.mode == "feishu-pilot":
            self.config["pilot_open_id"] = "ou_" + "a"*32
        self.store = access.Store(self.path/"state.db", self.config)
        return identity.create_app(self.config, self.store)

    async def start(self):
        verifier = secrets.token_hex(32)
        r = await self.client.post("/v1/auth/feishu/start", json={"challenge": challenge(verifier)})
        self.assertEqual(r.status, 200)
        self.assertEqual(r.headers["Cache-Control"], "no-store")
        obj = await r.json()
        self.assertEqual(set(obj), {"app_id", "state"})
        return obj["state"], verifier

    async def callback(self, state, **kw):
        return await self.client.get("/v1/auth/feishu/callback", params={"state": state, **kw},
                                     allow_redirects=False)

    async def ticket(self):
        state, verifier = await self.start()
        code = secrets.token_hex(16)
        r = await self.callback(state, code=code)
        self.assertEqual(r.status, 302)
        url = urlsplit(r.headers["Location"])
        self.assertEqual((url.scheme, url.netloc), ("org.hushtype.login", "return"))
        query = parse_qs(url.query)
        self.assertEqual(set(query), {"ticket", "state"})
        self.assertEqual(query["state"], [state])
        self.assertNotIn(code, r.headers["Location"])
        self.assertEqual((await self.callback(state, code=code)).status, 400)
        return {"ticket": query["ticket"][0], "verifier": verifier}

    async def complete(self, payload):
        return await self.client.post("/v1/auth/feishu/complete", json=payload)


class LoginTests(LoginFlow):
    async def test_tenant_and_per_account_sessions(self):
        async def login(tenant, user, status=200):
            with patch.object(identity, "user_info", AsyncMock(return_value={"tenant_key":tenant, "open_id":user})):
                ticket = await self.ticket()
                r = await self.complete({**ticket, "tenant_key":"our-tenant", "account":"chosen-by-client"})
                self.assertEqual(r.status, status)
                self.assertEqual((await self.complete(ticket)).status, 401)
                if status == 200:
                    return await r.json()
        await login("wrong-tenant", "one", 403)
        await login(None, "one", 403)
        await login("our-tenant", "", 403)
        a = await login("our-tenant", "one")
        b = await login("our-tenant", "two")
        c = await login("our-tenant", "one")
        self.assertNotEqual(a["account"], b["account"])
        self.assertEqual(a["account"], c["account"])
        self.assertNotEqual(a["token"], c["token"])
        self.assertLessEqual(a["expires_in"], 8 * 3600)
        self.assertNotIn(a["token"].encode(), (self.path/"state.db").read_bytes())
        self.assertNotIn(b"our-tenant", (self.path/"state.db").read_bytes())
        role = access.Reader(self.path/"state.db").role
        auth = "Bearer " + a["token"]
        self.assertEqual(role(auth), a["account"])
        r = await self.client.post("/v1/auth/logout", headers={"Authorization":auth}, json={})
        self.assertEqual(r.status, 200)
        self.assertIsNone(role(auth))
        self.assertEqual(role("Bearer "+c["token"]), c["account"])
        self.store.revoke(c["account"])
        self.assertIsNone(role("Bearer "+c["token"]))
        self.assertEqual(role("Bearer "+b["token"]), b["account"])
        with patch.object(time, "time", return_value=1e11):
            self.assertIsNone(role("Bearer "+b["token"]))

    async def test_cancel_origin_wrong_verifier_and_expiry(self):
        self.assertEqual((await self.callback("unknown", code="test")).status, 400)
        state, _ = await self.start()
        r = await self.callback(state, error="access_denied")
        self.assertIn("error=denied", r.headers["Location"])
        self.assertEqual((await self.callback(state, code="test")).status, 400)
        r = await self.client.post("/v1/auth/feishu/start", json={"challenge": "invalid"})
        self.assertEqual(r.status, 400)
        r = await self.client.post("/v1/auth/feishu/start", json={}, headers={"Origin":"https://example.org"})
        self.assertEqual(r.status, 403)
        with patch.object(identity, "user_info", AsyncMock()) as info:
            t = await self.ticket()
            r = await self.complete({**t, "verifier": secrets.token_hex(32)})
            self.assertEqual(r.status, 401)
            t = await self.ticket()
            with patch.object(identity, "monotonic", return_value=time.monotonic()+90):
                self.assertEqual((await self.complete(t)).status, 401)
            info.assert_not_called()
        self.assertEqual((await self.client.post("/v1/auth/invite",json={})).status,404)
        with self.assertRaises(ValueError):
            self.store.invite("test")

    async def test_provider_error_discloses_nothing(self):
        with patch.object(identity, "user_info", AsyncMock(side_effect=TimeoutError("sensitive"))):
            r = await self.complete(await self.ticket())
            self.assertEqual(r.status, 503)
            self.assertNotIn("sensitive", await r.text())


class PilotTests(LoginFlow):
    mode = "feishu-pilot"

    async def test_only_verified_owner_can_dictate(self):
        owner = self.config["pilot_open_id"]
        other = "ou_" + "b"*32
        for tenant, user in [("our-tenant", other), ("other-tenant", owner), ("our-tenant", None)]:
            with patch.object(identity, "user_info", AsyncMock(return_value={"tenant_key":tenant, "open_id":user})):
                t = await self.ticket()
                r = await self.complete({**t, "tenant_key":"our-tenant", "open_id":owner})
                self.assertEqual(r.status, 403)
                self.assertNotIn(owner, await r.text())
                self.assertEqual((await self.complete(t)).status, 401)
        with patch.object(identity, "user_info", AsyncMock(return_value={"tenant_key":"our-tenant", "open_id":owner})):
            r = await self.complete(await self.ticket())
            self.assertEqual(r.status, 200)
            result = await r.json()
            self.assertEqual(access.Reader(self.store.db).role("Bearer "+result["token"]), self.store.account(owner))
            self.assertNotIn(owner.encode(), self.store.db.read_bytes())
        self.assertEqual((await self.client.post("/v1/auth/invite", json={})).status, 404)

    async def test_pilot_cannot_be_silently_widened_or_reassigned(self):
        base = {k:v for k,v in self.config.items() if k != "pilot_open_id"}
        for value in ["", None, 123, "*", "ou_", "ou_123\n", ["ou_one"]]:
            with self.assertRaises(ValueError):
                access.check({**base, "pilot_open_id":value})
        with self.assertRaises(ValueError):
            access.check(base)
        with self.assertRaises(ValueError):
            access.check({**self.config, "mode":"feishu"})
        for replacement in [{**base, "mode":"feishu"}, {**base, "pilot_open_id":"ou_"+"b"*32}]:
            with self.assertRaises(ValueError):
                access.Store(self.store.db, replacement)


class FriendsTests(AioHTTPTestCase):
    async def get_application(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.db = Path(temp.name)/"state.db"
        config = {"mode":"invite","origin":"https://home.example.org"}
        self.store = access.Store(self.db, config)
        return identity.create_app(config, self.store)

    async def test_atomic_invitation_revoke_and_expire(self):
        async def accept(code):
            return await self.client.post("/v1/auth/invite", json={"code":code})
        code = self.store.invite("friend")
        self.assertNotIn(code.encode(), self.db.read_bytes())
        results = await asyncio.gather(*(accept(code) for _ in range(4)))
        self.assertEqual(sorted(r.status for r in results), [200,401,401,401])
        item = await next(r for r in results if r.status == 200).json()
        other = await (await accept(self.store.invite("other"))).json()
        self.assertNotEqual(other["account"], item["account"])
        auth = "Bearer "+item["token"]
        role = access.Reader(self.db).role
        self.assertEqual(role(auth), item["account"])
        another = self.store.invite("friend")
        self.store.revoke(self.store.account("friend"))
        self.assertIsNone(role(auth))
        self.assertEqual((await accept(another)).status, 401)
        code = self.store.invite("extra")
        with patch.object(time, "time", return_value=time.time()+901):
            self.assertEqual((await accept(code)).status, 401)
        for code in ["12345678", None, [], ""]:
            self.assertEqual((await accept(code)).status, 401)
        for path in ["invite", "pair", "auth/feishu/start", "dictate", "status"]:
            self.assertEqual((await self.client.post("/v1/"+path, json={})).status, 404)


class MemberTests(AioHTTPTestCase):
    async def get_application(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        db = Path(temp.name)/"state.db"
        self.store = access.Store(db, {"mode":"invite","origin":"https://home.example.org"})
        self.member = self.store.accept(self.store.invite("first"))
        self.headers = {"Authorization":"Bearer "+self.member["token"]}
        return gateway.create_app(members=access.Reader(db))

    async def test_member_does_not_have_personal_or_admin_routes(self):
        for path in ["invite","pair","auth/invite","auth/logout"]:
            self.assertEqual((await self.client.post("/v1/"+path,headers=self.headers)).status,404)
        for headers in [{}, {"Authorization":"Bearer "+"a"*64}, {**self.headers,"Origin":"https://example.org"}]:
            with self.assertRaises(WSServerHandshakeError):
                await self.client.ws_connect("/v1/dictate",headers=headers)
        with patch.object(gateway, "ready", AsyncMock(return_value=True)):
            ws = await self.client.ws_connect("/v1/dictate", headers=self.headers)
            self.assertEqual((await ws.receive_json())["type"], "ready")
            with self.assertRaises(WSServerHandshakeError):
                await self.client.ws_connect("/v1/dictate", headers=self.headers)
            self.store.revoke(self.member["account"])
            await ws.send_json({"type":"start"})
            await ws.send_bytes(b"\0"*32)
            await ws.send_json({"type":"finish"})
            self.assertIn((await ws.receive(timeout=2)).type, [WSMsgType.CLOSE,WSMsgType.CLOSED])
            self.assertEqual((await self.client.get("/v1/status", headers=self.headers)).status,401)
            await ws.close()

    async def test_member_captions_never_request_or_apply_a_personal_draft(self):
        with patch.object(gateway, "ready", AsyncMock(return_value=True)), \
             patch.object(gateway.engine, "recognize", AsyncMock(return_value=("hush type", "en"))), \
             patch.object(gateway.engine, "tidy", AsyncMock(return_value="Done.")) as edit:
            ws = await self.client.ws_connect("/v1/dictate", headers=self.headers)
            self.assertEqual(await ws.receive_json(), {"type":"ready"})
            await ws.send_json({"type":"start","preview":True,"captions":True})
            await ws.send_json({"type":"context","text":"HushType"})
            await ws.send_bytes(b"\x01\x02"*4000)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(), {"type":"transcript","text":"hush type"})
            self.assertEqual(await ws.receive_json(), {"type":"final","text":"Done."})
            self.assertNotIn("context", edit.call_args.kwargs)
            await ws.close()

    async def test_parallel_members_never_share_audio_or_results(self):
        other = self.store.accept(self.store.invite("second"))
        arrived = asyncio.Event()
        seen = []

        async def recognize(_, pcm):
            seen.append(pcm)
            if len(seen) == 2:
                arrived.set()
            await asyncio.wait_for(arrived.wait(), 2)
            return ("Alpha." if pcm[0] == 1 else "Beta.", "en")

        async def dictate(member, signal):
            ws = await self.client.ws_connect("/v1/dictate", headers={"Authorization":"Bearer "+member["token"]})
            try:
                self.assertEqual((await ws.receive_json())["type"], "ready")
                await ws.send_json({"type":"start", "account":"forged"})
                await ws.send_bytes(bytes([signal])*3200)
                await ws.send_json({"type":"finish"})
                return await ws.receive_json(timeout=3)
            finally:
                await ws.close()

        async def preserve(_, raw, lang):
            return raw

        with patch.object(gateway, "ready", AsyncMock(return_value=True)), \
             patch.object(gateway.engine, "recognize", recognize), patch.object(gateway.engine, "tidy", preserve):
            first, second = await asyncio.gather(dictate(self.member,1), dictate(other,2))
        self.assertEqual(first, {"type":"final","text":"Alpha."})
        self.assertEqual(second, {"type":"final","text":"Beta."})
        self.assertCountEqual(seen,[b"\x01"*3200,b"\x02"*3200])

    async def test_revoke_during_inference_withholds_final(self):
        entered, release = asyncio.Event(), asyncio.Event()
        async def slow(_, tasks):
            entered.set()
            await release.wait()
            return "Do not deliver"
        with patch.object(gateway,"ready",AsyncMock(return_value=True)), \
             patch.object(gateway.engine,"assemble",slow), patch.object(gateway.engine,"recognize",AsyncMock()):
            ws = await self.client.ws_connect("/v1/dictate",headers=self.headers)
            await ws.receive_json()
            await ws.send_json({"type":"start"})
            await ws.send_bytes(b"\x01\x02"*16000)
            await ws.send_json({"type":"finish"})
            await asyncio.wait_for(entered.wait(),2)
            self.store.revoke(self.member["account"])
            release.set()
            self.assertEqual((await ws.receive(timeout=2)).type,WSMsgType.CLOSE)
            await ws.close()


class HomeTests(AioHTTPTestCase):
    async def get_application(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        db = Path(temp.name)/"home.db"
        store = access.Store(db, {"mode":"invite","origin":"https://home.example.org"})
        self.member = store.accept(store.invite("owner"))
        self.headers = {"Authorization":"Bearer "+self.member["token"]}
        self.worker = AsyncMock(return_value="Home.")
        return gateway.create_app(members=access.Reader(db), local=self.worker)

    async def test_home_uses_only_local_worker(self):
        with patch.object(gateway, "ready", AsyncMock(side_effect=AssertionError("no model network"))), \
             patch.object(gateway.engine, "recognize", AsyncMock(side_effect=AssertionError("no GPU"))):
            r = await self.client.get("/v1/status", headers=self.headers)
            self.assertTrue((await r.json())["ready"])
            ws = await self.client.ws_connect("/v1/dictate", headers=self.headers)
            self.assertEqual((await ws.receive_json())["type"], "ready")
            await ws.send_json({"type":"start","preview":True,"captions":True})
            for _ in range(25):
                await ws.send_bytes(b"\x01\x02"*16000)
            await ws.send_json({"type":"finish"})
            self.assertEqual(await ws.receive_json(), {"type":"final","text":"Home."})
            self.worker.assert_awaited_once_with(b"\x01\x02"*(25*16000))
            await ws.close()
