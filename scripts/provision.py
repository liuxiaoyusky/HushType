"""Use a private Mac enrollment file to pair a device over pinned TLS; never print tokens."""
import asyncio
import hashlib
import os
from pathlib import Path
import sys
from aiohttp import ClientSession, Fingerprint

ROOT = Path(__file__).resolve().parents[1]
BASE = "https://" + os.environ["HUSH_HOST"] + ":47351/v1/"
PIN = Fingerprint(hashlib.sha256((ROOT/"Resources/public.cer").read_bytes()).digest())

async def main(target):
    admin = (ROOT/".secrets/mac.onetime").read_text().strip()
    if target.exists():
        raise FileExistsError("destination already exists")
    async with ClientSession(trust_env=False) as session:
        async with session.post(BASE+"invite",ssl=PIN,allow_redirects=False,headers={"Authorization":"Bearer "+admin}) as res:
            res.raise_for_status()
            code = (await res.json())["code"]
        async with session.post(BASE+"pair",ssl=PIN,allow_redirects=False,json={"code":code}) as res:
            res.raise_for_status()
            token = (await res.json())["token"]
        with target.open("x") as file:
            file.write(token)
        print("Provisioned private device. Revocation ID:",hashlib.sha256(token.encode()).hexdigest()[:12])

if __name__ == "__main__":
    os.umask(0o077)
    asyncio.run(main(Path(sys.argv[1])))
