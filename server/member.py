"""Optional voice gateway, isolated from login secrets and the personal device registry."""
import logging
from pathlib import Path

from aiohttp import web
from .access import Reader
from .gateway import create_app


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    members = Reader(Path("/state/members.db"))
    web.run_app(create_app(members=members, warmup=True), host="0.0.0.0", port=8080,
                print=None, access_log=None, handler_cancellation=True)
