"""Run inside the model network with synthetic samples, never on a public listener."""
import asyncio
from pathlib import Path
import tempfile
import time

from aiohttp import WSMsgType
from aiohttp.test_utils import TestClient, TestServer
from server import access, gateway, identity
from fixtures import check, sample, KINDS


async def exercise(folder):
    config = {"mode":"invite","origin":"https://test.example.org"}
    db = folder/"qa.db"
    store = access.Store(db,config)
    async with TestClient(TestServer(identity.create_app(config,store),host="127.0.0.1")) as auth, \
               TestClient(TestServer(gateway.create_app(members=access.Reader(db)),host="127.0.0.1")) as speech:
        code = store.invite("fixture-only")
        login = await auth.post("/v1/auth/invite", json={"code":code})
        assert login.status == 200
        credential = (await login.json())["token"]
        headers = {"Authorization":"Bearer "+credential}
        assert (await auth.post("/v1/auth/invite",json={"code":code})).status == 401
        assert (await speech.post("/v1/invite",headers=headers)).status == 404
        for name in ("cancel",*KINDS):
            pcm = sample("mix" if name == "cancel" else name)
            ws = await speech.ws_connect("/v1/dictate",headers=headers)
            try:
                assert (await ws.receive_json(timeout=5))["type"] == "ready"
                live = name in ("cancel","mix","yue")
                await ws.send_json({"type":"start", "preview":live})
                for i in range(0,len(pcm),3200):
                    await ws.send_bytes(pcm[i:i+3200])
                    if live and i+3200 == 3*32000:
                        draft = await ws.receive_json(timeout=6)
                        assert draft["type"] == "partial" and draft["text"]
                if name == "cancel":
                    await ws.send_json({"type":"cancel"})
                    assert (await ws.receive(timeout=3)).type == WSMsgType.CLOSE
                    print("cancel after preview: no final", flush=True)
                    continue
                began = time.monotonic()
                await ws.send_json({"type":"finish"})
                result = await ws.receive_json(timeout=40)
                assert result["type"] == "final"
                check(name, result["text"])
                print(name, "preview" if live else "final-only", "passed, tail ms", round((time.monotonic()-began)*1000), flush=True)
                assert (await ws.receive(timeout=3)).type == WSMsgType.CLOSE
            finally:
                await ws.close()
        assert (await auth.post("/v1/auth/logout",json={},headers=headers)).status == 200
        assert (await speech.get("/v1/status",headers=headers)).status == 401
        assert credential.encode() not in db.read_bytes()
        print("PASS isolated member with real models and in-memory audio")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as work:
        asyncio.run(exercise(Path(work)))
