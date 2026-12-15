"""Local operator commands and opaque member credentials. Uses only the standard library."""
import argparse
from contextlib import closing
import getpass
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import time

ROOT = Path("access-data")
FEISHU_MODES = ("feishu", "feishu-pilot")
HEX = re.compile(r"[0-9a-f]{64}")
ORIGIN = re.compile(r"https://(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}")


def check(config):
    mode = config.get("mode")
    if mode not in (*FEISHU_MODES, "invite") or not ORIGIN.fullmatch(config.get("origin", "")):
        raise ValueError("Expected one mode and an HTTPS origin without a path or port")
    if mode in FEISHU_MODES and (not re.fullmatch(r"cli_[a-zA-Z0-9]+", config.get("app_id", ""))
                                 or not config.get("app_secret", "").strip()
                                 or not config.get("tenant_key", "").strip()):
        raise ValueError("Missing Feishu application or enterprise")
    if mode == "feishu-pilot":
        owner = config.get("pilot_open_id")
        if not isinstance(owner, str) or not re.fullmatch(r"ou_[a-zA-Z0-9_-]{16,128}", owner):
            raise ValueError("The pilot requires one verified open_id from this Feishu app")
    elif "pilot_open_id" in config:
        raise ValueError("A single pilot account requires feishu-pilot mode")


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


class Reader:
    """Voice workers see a read-only database, never the login config or raw tokens."""
    def __init__(self, db):
        self.db = db

    def role(self, header):
        if not header.startswith("Bearer ") or not HEX.fullmatch(header[7:]):
            return None
        try:
            with closing(sqlite3.connect(self.db.resolve().as_uri()+"?mode=ro", uri=True, timeout=0.1)) as db:
                row = db.execute("SELECT account FROM sessions WHERE digest=? AND expires>?",
                                 (digest(header[7:]), int(time.time()))).fetchone()
                return row[0] if row else None
        except sqlite3.Error:
            return None


class Store:
    def __init__(self, db, config):
        check(config)
        self.mode = config["mode"]
        self.db = db
        scope = [self.mode, config["origin"], config.get("app_id"), config.get("tenant_key")]
        self.pilot = config.get("pilot_open_id")
        if self.pilot:
            scope.append(self.pilot)
        policy = digest(json.dumps(scope))
        with closing(sqlite3.connect(db)) as conn, conn:
            conn.execute("CREATE TABLE IF NOT EXISTS deployment (id INTEGER PRIMARY KEY, policy TEXT, salt BLOB)")
            conn.execute("CREATE TABLE IF NOT EXISTS sessions (digest TEXT PRIMARY KEY, account TEXT, expires INTEGER)")
            conn.execute("CREATE TABLE IF NOT EXISTS invites (digest TEXT PRIMARY KEY, account TEXT UNIQUE, expires INTEGER)")
            conn.execute("INSERT OR IGNORE INTO deployment VALUES (1,?,?)", (policy, secrets.token_bytes(32)))
            persisted, self.salt = conn.execute("SELECT policy,salt FROM deployment WHERE id=1").fetchone()
            if persisted != policy:
                raise ValueError("Use a separate data directory for each deployment")
        db.chmod(0o600)

    def account(self, user):
        return hmac.new(self.salt, user.encode(), "sha256").hexdigest()

    def invite(self, name):
        if self.mode != "invite" or not name.strip():
            raise ValueError("Invitations require home mode and a distinct member name")
        code = secrets.token_hex(32)
        with closing(sqlite3.connect(self.db)) as conn, conn:
            conn.execute("DELETE FROM invites WHERE expires<=?", (int(time.time()),))
            conn.execute("INSERT OR REPLACE INTO invites VALUES (?,?,?)",
                         (digest(code), self.account(name), int(time.time())+900))
        return code

    def accept(self, code):
        if self.mode != "invite" or not isinstance(code, str) or not HEX.fullmatch(code):
            return None
        with closing(sqlite3.connect(self.db)) as conn, conn:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute("SELECT account FROM invites WHERE digest=? AND expires>?",
                               (digest(code), int(time.time()))).fetchone()
            if not row:
                return None
            conn.execute("DELETE FROM invites WHERE digest=?", (digest(code),))
            return self._issue(conn, row[0], 30 * 86400)

    def feishu(self, open_id):
        if self.mode not in FEISHU_MODES:
            raise ValueError("Not in Feishu mode")
        if self.mode == "feishu-pilot" and open_id != self.pilot:
            return None
        with closing(sqlite3.connect(self.db)) as conn, conn:
            return self._issue(conn, self.account(open_id), 8 * 3600)

    @staticmethod
    def _issue(conn, account, lifetime):
        token = secrets.token_hex(32)
        now = int(time.time())
        conn.execute("DELETE FROM sessions WHERE expires<=?", (now,))
        conn.execute("INSERT INTO sessions VALUES (?,?,?)", (digest(token), account, now+lifetime))
        return {"account":account, "token":token, "expires_in":lifetime}

    def logout(self, token):
        with closing(sqlite3.connect(self.db)) as conn, conn:
            conn.execute("DELETE FROM sessions WHERE digest=?", (digest(token),))

    def revoke(self, account):
        with closing(sqlite3.connect(self.db)) as conn, conn:
            conn.execute("DELETE FROM sessions WHERE account=?", (account,))
            conn.execute("DELETE FROM invites WHERE account=?", (account,))


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser(description="Run on the host, from the project root as the service user")
    commands = p.add_subparsers(required=True, dest="command")
    setup = commands.add_parser("init")
    setup.add_argument("origin")
    setup.add_argument("--mode", choices=[*FEISHU_MODES, "invite"], required=True)
    commands.add_parser("invite").add_argument("name")
    commands.add_parser("revoke").add_argument("name", help="Home member name or Feishu open_id")
    args = p.parse_args()
    config_file = ROOT/"identity.json"
    db = ROOT/"state"/"members.db"
    if args.command == "init":
        config = {"mode":args.mode, "origin":args.origin}
        if args.mode in FEISHU_MODES:
            config.update(app_id=input("App ID: ").strip(), tenant_key=input("Tenant key: ").strip(),
                          app_secret=getpass.getpass("App Secret: ").strip())
            if args.mode == "feishu-pilot":
                config["pilot_open_id"] = input("Only permitted open_id for this app: ").strip()
        check(config)
        if config_file.exists() or db.exists():
            p.error("Already initialized. Reuse this deployment or create a separate directory.")
        db.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        Store(db, config)
        with config_file.open("x") as f:
            json.dump(config, f)
        print("Member access initialized. No network listener started.")
        return
    store = Store(db, json.loads(config_file.read_text()))
    if args.command == "revoke":
        store.revoke(store.account(args.name))
        print("Active sessions and pending invitations revoked for that identifier.")
        return
    if store.mode != "invite" or not args.name.strip():
        p.error("Home mode and a distinct member name required.")
    with (ROOT/"invitation.onetime").open("x") as f:
        f.write(store.invite(args.name))
    print("Saved access-data/invitation.onetime. Share once via a trusted channel and remove the file within 15 minutes.")


if __name__ == "__main__":
    main()
