"""Optional login service. No microphone, voice routes, model network or personal pairing keys."""
import base64
import hashlib
import hmac
import json
import logging
import os
from pathlib import Path
import re
import secrets
from time import monotonic
from urllib.parse import urlencode

from aiohttp import ClientError, ClientSession, ClientTimeout, DummyCookieJar, web
from .access import FEISHU_MODES, HEX, Store, check

CALLBACK = "/v1/auth/feishu/callback"
TOKEN = "https://accounts.feishu.cn/oauth/v3/token"
USER = "https://open.feishu.cn/open-apis/authen/v1/user_info"


async def user_info(config, code, verifier):
    form = {"grant_type":"authorization_code", "client_id":config["app_id"],
            "client_secret":config["app_secret"], "redirect_uri":config["origin"]+CALLBACK,
            "code":code, "code_verifier":verifier}
    async with ClientSession(trust_env=False, cookie_jar=DummyCookieJar(), timeout=ClientTimeout(total=6)) as http:
        async with http.post(TOKEN, data=form, allow_redirects=False) as r:
            if r.status != 200:
                raise ValueError()
            result = await r.json()
            token = result.get("access_token")
            if result.get("error") or result.get("code") != 0 or not isinstance(token, str) or not token:
                raise ValueError()
        async with http.get(USER, headers={"Authorization":"Bearer "+token}, allow_redirects=False) as r:
            if r.status != 200:
                raise ValueError()
            result = await r.json()
            if result.get("code") != 0 or not isinstance(result.get("data"), dict):
                raise ValueError()
            return result["data"]


@web.middleware
async def protect(request, handler):
    # Only the registered OAuth GET is navigated by a browser.
    try:
        if request.path != CALLBACK:
            if request.headers.get("Origin") or request.query_string:
                raise web.HTTPForbidden()
            if request.method == "POST" and request.content_type != "application/json":
                raise web.HTTPBadRequest()
        response = await handler(request)
    except web.HTTPException as e:
        response = web.Response(status=e.status)
    except Exception:
        response = web.Response(status=503)
    response.headers.update({"Cache-Control":"no-store", "Referrer-Policy":"no-referrer",
                             "Content-Security-Policy":"default-src 'none'; frame-ancestors 'none'"})
    return response


async def body(request):
    try:
        obj = await request.json()
    except (ValueError, LookupError):
        raise web.HTTPBadRequest()
    if not isinstance(obj, dict):
        raise web.HTTPBadRequest()
    return obj


def create_app(config, store):
    check(config)
    if store.mode != config["mode"] or store.pilot != config.get("pilot_open_id"):
        raise ValueError("Mismatched access mode")
    app = web.Application(client_max_size=2048, middlewares=[protect])
    # A single process, bounded memory, no authorization codes on disk.
    pending = {}
    tickets = {}

    def expire():
        for cache in (pending, tickets):
            for key in [k for k, value in cache.items() if value[0] <= monotonic()]:
                del cache[key]

    async def start(request):
        challenge = (await body(request)).get("challenge")
        if not isinstance(challenge, str) or not re.fullmatch(r"[\w-]{43}", challenge, re.ASCII):
            raise web.HTTPBadRequest()
        expire()
        if len(pending)+len(tickets) >= 256:
            raise web.HTTPTooManyRequests()
        state = secrets.token_hex(32)
        pending[state] = (monotonic()+300, challenge)
        return web.json_response({"app_id":config["app_id"], "state":state})

    async def callback(request):
        expire()
        q = request.query
        if len(q.getall("state", [])) != 1 or len(q.getall("code", [])) > 1:
            raise web.HTTPBadRequest()
        state = q["state"]
        attempt = pending.pop(state, None)
        if not attempt:
            raise web.HTTPBadRequest()
        params = {"state":state}
        if "error" in q or not 0 < len(q.get("code", "")) <= 1024:
            params["error"] = "denied"
        else:
            ticket = secrets.token_hex(32)
            tickets[ticket] = (monotonic()+60, attempt[1], q["code"])
            params["ticket"] = ticket
        return web.Response(status=302, headers={"Location":"org.hushtype.login://return?"+urlencode(params)})

    async def complete(request):
        obj = await body(request)
        ticket, verifier = obj.get("ticket"), obj.get("verifier")
        if not isinstance(ticket, str) or not isinstance(verifier, str) or not HEX.fullmatch(verifier):
            raise web.HTTPUnauthorized()
        expire()
        entry = tickets.pop(ticket, None)
        proof = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
        if not entry or not hmac.compare_digest(proof, entry[1]):
            raise web.HTTPUnauthorized()
        try:
            info = await user_info(config, entry[2], verifier)
        except (ClientError, TimeoutError, ValueError, AttributeError):
            raise web.HTTPServiceUnavailable()
        user = info.get("open_id")
        if info.get("tenant_key") != config["tenant_key"] or not isinstance(user, str) or not user.strip():
            raise web.HTTPForbidden()
        session = store.feishu(user)
        if not session:
            raise web.HTTPForbidden()
        return web.json_response(session)

    async def invite(request):
        session = store.accept((await body(request)).get("code"))
        if not session:
            raise web.HTTPUnauthorized()
        return web.json_response(session)

    async def logout(request):
        bearer = request.headers.get("Authorization", "")
        if not bearer.startswith("Bearer ") or not HEX.fullmatch(bearer[7:]):
            raise web.HTTPUnauthorized()
        store.logout(bearer[7:])
        return web.json_response({"ok":True})

    if config["mode"] in FEISHU_MODES:
        app.add_routes([web.post("/v1/auth/feishu/start", start), web.get(CALLBACK, callback, allow_head=False),
                        web.post("/v1/auth/feishu/complete", complete)])
    else:
        app.add_routes([web.post("/v1/auth/invite", invite)])
    app.add_routes([web.post("/v1/auth/logout", logout)])
    return app


if __name__ == "__main__":
    os.umask(0o077)
    logging.disable(logging.CRITICAL)
    config = json.loads(Path("/identity.json").read_text())
    store = Store(Path("/state/members.db"), config)
    web.run_app(create_app(config, store), host="0.0.0.0", port=8080, print=None, access_log=None,
                handler_cancellation=True)
