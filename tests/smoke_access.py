"""Exercise the shipped nginx rules over loopback TLS. No real domain, app or model needed."""
import asyncio
import base64
from contextlib import AsyncExitStack
import hashlib
from pathlib import Path
import secrets
import shutil
import ssl
import subprocess
import sys
import tempfile
from unittest.mock import AsyncMock, patch
from urllib.parse import parse_qs, urlsplit

from aiohttp import ClientSession, web, WSServerHandshakeError, WSMsgType
from aiohttp.test_utils import TestServer, unused_port
from server import access, engine, gateway, identity


async def main():
    nginx = shutil.which("nginx")
    if not nginx:
        raise SystemExit("Install nginx for this isolated integration test.")
    with tempfile.TemporaryDirectory() as tmp:
        async with AsyncExitStack() as stack:
            await exercise(Path(tmp), stack, nginx)


async def exercise(folder, stack, nginx):
    cfg = {"mode":"feishu-pilot", "pilot_open_id":"ou_"+"a"*32,
           "origin":"https://voice.example.org", "tenant_key":"allowed",
           "app_id":"cli_local", "app_secret":secrets.token_hex(20)}
    db = folder/"members.db"
    store = access.Store(db, cfg)
    verifier = secrets.token_hex(32)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    grant, upstream = secrets.token_hex(20), secrets.token_hex(24)
    calls = []

    async def token(request):
        assert request.content_type == "application/x-www-form-urlencoded"
        assert dict(await request.post()) == {"client_id":cfg["app_id"], "client_secret":cfg["app_secret"],
            "grant_type":"authorization_code", "redirect_uri":cfg["origin"]+identity.CALLBACK,
            "code":grant, "code_verifier":verifier}
        calls.append("exchange")
        return web.json_response({"code":0,"access_token":upstream})

    async def info(request):
        assert request.headers.get("Authorization") == "Bearer "+upstream
        assert not request.query and not request.cookies
        calls.append("identity")
        return web.json_response({"code":0,"data":{"tenant_key":"allowed","open_id":cfg["pilot_open_id"]}})

    provider = web.Application()
    provider.add_routes([web.post("/token",token),web.get("/info",info)])
    async def serve(app):
        server = TestServer(app, host="127.0.0.1")
        await server.start_server(access_log=None)
        stack.push_async_callback(server.close)
        return server

    fake = await serve(provider)
    stack.enter_context(patch.object(identity, "TOKEN", str(fake.make_url("/token"))))
    stack.enter_context(patch.object(identity, "USER", str(fake.make_url("/info"))))
    auth = await serve(identity.create_app(cfg, store))
    voice = await serve(gateway.create_app(members=access.Reader(db)))
    stack.enter_context(patch.object(gateway, "ready", AsyncMock(return_value=True)))
    stack.enter_context(patch.object(engine, "recognize", AsyncMock(return_value=("Hello world.", "en"))))
    stack.enter_context(patch.object(engine, "assemble", AsyncMock(return_value="Hello world.")))

    port = unused_port()
    subprocess.run(["openssl","req","-x509","-newkey","ec","-pkeyopt","ec_paramgen_curve:prime256v1",
                    "-nodes","-days","1","-subj","/CN=127.0.0.1","-addext","subjectAltName=IP:127.0.0.1",
                    "-keyout","privkey.pem","-out","fullchain.pem"], cwd=folder, check=True, stderr=subprocess.DEVNULL)
    rules = Path("server/member.nginx.conf").read_text()
    rules = rules.replace("voice.example.org","127.0.0.1").replace("/etc/hushtype/", str(folder)+"/")
    stream = ""
    if "--passthrough" in sys.argv:
        inner = unused_port()
        while inner == port:
            inner = unused_port()
        edge = Path("server/member.stream.conf").read_text()
        edge = edge.replace("listen 443;",f"listen 127.0.0.1:{port};").replace(":47354",f":{inner}")
        stream = "stream {\n"+edge+"\n}\n"
        rules = rules.replace("listen 443 ssl;", f"listen 127.0.0.1:{inner} ssl proxy_protocol;\n"
                              "    set_real_ip_from 127.0.0.1;\n    real_ip_header proxy_protocol;")
    else:
        rules = rules.replace("listen 443 ssl;", f"listen 127.0.0.1:{port} ssl;")
    rules = rules.replace(":47352",f":{voice.port}").replace(":47353",f":{auth.port}")
    config = folder/"nginx.conf"
    config.write_text("daemon off; master_process off; pid nginx.pid; error_log stderr crit;\n"
                      "events {} "+stream+"http { access_log off; client_body_temp_path body; proxy_temp_path proxy;\n"
                      "fastcgi_temp_path fastcgi; scgi_temp_path scgi; uwsgi_temp_path uwsgi;\n"+rules+"\n}")
    base = [nginx, "-p", str(folder)+"/", "-c", str(config), "-e", "stderr"]
    subprocess.run(base+["-t","-q"], check=True)
    child = await asyncio.create_subprocess_exec(*base)
    try:
        url = f"https://127.0.0.1:{port}"
        tls = ssl.create_default_context(cafile=folder/"fullchain.pem")
        tls.minimum_version = ssl.TLSVersion.TLSv1_3
        async with ClientSession(trust_env=False) as http:
            for _ in range(60):
                try:
                    _, writer = await asyncio.open_connection("127.0.0.1",port,ssl=tls)
                    writer.close()
                    await writer.wait_closed()
                    break
                except ConnectionRefusedError:
                    await asyncio.sleep(0.05)
            for route in ["invite","pair","chat/completions","auth/invite","admin"]:
                r = await http.post(url+"/v1/"+route, json={}, ssl=tls)
                assert r.status == 404, (route,r.status)
            assert (await http.get(url+"/v1/status",ssl=tls)).status == 401
            r = await http.post(url+"/v1/auth/feishu/start",json={"challenge":challenge},ssl=tls)
            state = (await r.json())["state"]
            r = await http.get(url+identity.CALLBACK,params={"state":state,"code":grant},
                               allow_redirects=False,ssl=tls)
            assert r.status == 302 and r.headers["Referrer-Policy"]=="no-referrer"
            proof = parse_qs(urlsplit(r.headers["Location"]).query)
            assert proof["state"] == [state]
            r = await http.post(url+"/v1/auth/feishu/complete",ssl=tls,
                                json={"ticket":proof["ticket"][0],"verifier":verifier})
            assert r.status == 200 and r.headers["Cache-Control"] == "no-store"
            result = await r.json()
            assert set(result) == {"account","token","expires_in"}
            headers = {"Authorization":"Bearer "+result["token"]}
            assert (await http.get(url+"/v1/status",headers=headers,ssl=tls)).status == 200
            socket = url.replace("https:", "wss:")+"/v1/dictate"
            async with http.ws_connect(socket, headers=headers,ssl=tls) as ws:
                assert await ws.receive_json() == {"type":"ready"}
                await ws.send_json({"type":"start"})
                await ws.send_bytes(b"\0"*32000)
                await ws.send_json({"type":"finish"})
                assert await ws.receive_json() == {"type":"final","text":"Hello world."}
                assert (await ws.receive()).type == WSMsgType.CLOSE
            assert calls == ["exchange","identity"]
            r = await http.post(url+"/v1/auth/logout",json={},headers=headers,ssl=tls)
            assert r.status == 200
            try:
                async with http.ws_connect(socket, headers=headers,ssl=tls):
                    raise AssertionError("logged-out token accepted")
            except WSServerHandshakeError as e:
                assert e.status == 401
            for value in (grant, verifier, upstream, cfg["app_secret"], result["token"], "Hello world."):
                assert value.encode() not in db.read_bytes()
            print("PASS", "TCP passthrough" if stream else "HTTPS edge",
                  "nginx TLS 1.3, isolated OAuth exchange, WSS, private route denial, logout")
    finally:
        if child.returncode is None:
            child.terminate()
        await child.wait()


if __name__ == "__main__":
    asyncio.run(main())
