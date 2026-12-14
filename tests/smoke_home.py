"""Loopback-only home deployment test with real local speech and generated fixtures."""
import asyncio
import json
from pathlib import Path
import tempfile

from aiohttp import WSMsgType
from aiohttp.test_utils import TestClient, TestServer
from server import access, home
from fixtures import sample, check


async def main(folder):
    config = {"mode":"invite","origin":"https://voice.example.org"}
    (folder/"identity.json").write_text(json.dumps(config))
    (folder/"state").mkdir()
    voice, login = home.apps(folder)
    store = access.Store(folder/"state/members.db",config)
    async with TestClient(TestServer(login)) as auth, TestClient(TestServer(voice)) as service:
        for name in ["zh","mix","en","yue"]:
            code = store.invite(name)
            r = await auth.post("/v1/auth/invite",json={"code":code})
            headers = {"Authorization":"Bearer "+(await r.json())["token"]}
            ws = await service.ws_connect("/v1/dictate",headers=headers)
            assert (await ws.receive_json())["type"] == "ready"
            await ws.send_json({"type":"start", "preview":True})
            data = sample(name)
            for start in range(0,len(data),3200):
                await ws.send_bytes(data[start:start+3200])
            await ws.send_json({"type":"finish"})
            event = await ws.receive_json(timeout=30)
            assert event["type"] == "final"
            check(name,event["text"])
            assert (await ws.receive()).type == WSMsgType.CLOSE
            await ws.close()
            store.revoke(store.account(name))
            assert (await service.get("/v1/status",headers=headers)).status == 401
            print(name,"CPU dictation and revocation passed",flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        asyncio.run(main(Path(work)))
