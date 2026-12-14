"""Private WSS test. Use a disposable test enrollment, never a chat or microphone."""
import asyncio
import hashlib
import sys
import time
import os

from aiohttp import ClientSession, Fingerprint, WSServerHandshakeError, WSMsgType
from fixtures import ROOT, KINDS, check, sample

PIN = Fingerprint(hashlib.sha256((ROOT/"Resources/public.cer").read_bytes()).digest())
URL = "wss://" + os.environ["HUSH_HOST"] + ":47351/v1/dictate"


async def main():
    token = (ROOT/".secrets/test-device").read_text().strip()
    async with ClientSession(trust_env=False) as http:
        try:
            await http.ws_connect(URL, ssl=PIN)
        except WSServerHandshakeError as exc:
            assert exc.status == 401
            print("Unauthorized rejected", flush=True)
        else:
            raise AssertionError("missing authentication")
        headers = {"Authorization":"Bearer "+token}
        for name in sys.argv[1:] or ("cancel", *KINDS):
            pcm = sample("mix" if name == "cancel" else name)
            async with http.ws_connect(URL,headers=headers,ssl=PIN,compress=0) as ws:
                assert (await ws.receive_json(timeout=6))["type"] == "ready"
                await ws.send_json({"type":"start"})
                for i in range(0,len(pcm),3200):
                    packet = pcm[i:i+3200]
                    await ws.send_bytes(packet)
                    if name != "cancel":
                        await asyncio.sleep(len(packet)/32000)
                if name == "cancel":
                    await ws.send_json({"type":"cancel"})
                    assert (await ws.receive(timeout=6)).type == WSMsgType.CLOSE
                    print("Cancelled without delivering a result",flush=True)
                    continue
                before = time.monotonic()
                await ws.send_json({"type":"finish"})
                reply = await ws.receive_json(timeout=30)
                assert reply["type"] == "final"
                check(name,reply["text"])
                print(name, "speech",round(len(pcm)/32000,2),
                      "tail",round(time.monotonic()-before,3),"passed",flush=True)


if __name__=="__main__":
    asyncio.run(main())
