"""Exercise the Swift split receive/send loop with no remote server or account."""
import asyncio
from aiohttp import web
from aiohttp.test_utils import TestServer


async def main():
    seen = []
    async def listen(request):
        ws = web.WebSocketResponse()
        await ws.prepare(request)
        supported = len(seen) == 2
        await ws.send_json({"type":"ready","draftContext":True} if supported else {"type":"ready"})
        start = await ws.receive_json()
        seen.append(start)
        assert await ws.receive_bytes() == b"\x01"*3200
        if supported:
            assert await ws.receive_json() == {"type":"context", "text":'Example "term"'}
            await ws.send_json({"type":"transcript","text":"premature"})
        if start.get("preview"):
            await ws.send_json({"type":"partial","text":"draft"})
        assert await ws.receive_json() == {"type":"finish"}
        if start.get("preview"):
            await ws.send_json({"type":"partial","text":"late"})
        if supported:
            await ws.send_json({"type":"transcript","text":"complete"})
        await ws.send_json({"type":"final","text":"Final."})
        await ws.close()
        return ws

    app = web.Application()
    app.router.add_get("/",listen)
    async with TestServer(app,host="127.0.0.1") as server:
        process = await asyncio.create_subprocess_exec(".build/StreamProbe", str(server.port))
        try:
            assert await asyncio.wait_for(process.wait(),12) == 0
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()
    assert seen == [{"type":"start","preview":True},{"type":"start"}] + [
        {"type":"start","preview":True,"captions":True}
    ]*2


if __name__ == "__main__":
    asyncio.run(main())
