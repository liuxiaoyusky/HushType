#!/bin/sh
# Run on the private server. The DNS name must match the clients' HushHost.
set -eu
cd "$(dirname "$0")/.."
umask 077
: "${HUSH_HOST:?Set HUSH_HOST to your private DNS name}"
python3 - "$HUSH_HOST" <<'PY'
import sys
from scripts.configure import is_domain

host = sys.argv[1]
if not is_domain(host) or host.endswith(".invalid"):
    sys.exit("Invalid private DNS name")
PY
mkdir -p private
if [ ! -e private/server.key ] && [ ! -e private/server.crt ]; then
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
      -subj "/CN=HushType" -addext "subjectAltName=DNS:$HUSH_HOST" \
      -addext 'extendedKeyUsage=serverAuth' -keyout private/server.key -out private/server.crt
fi
test -s private/server.key && test -s private/server.crt || { echo "Incomplete server key pair" >&2; exit 1; }
openssl x509 -in private/server.crt -noout -checkend 0
openssl verify -CAfile private/server.crt -verify_hostname "$HUSH_HOST" private/server.crt || {
    echo "Existing certificate has a different host. Check HUSH_HOST before rotating." >&2
    exit 1
}
openssl x509 -in private/server.crt -outform DER -out server/public.cer
if [ ! -e private/admin.sha256 ]; then
    python3 - <<'PY'
import secrets, hashlib
from pathlib import Path
token = secrets.token_hex(32)
with Path("private/mac.onetime").open("x") as f:
    f.write(token)
with Path("private/admin.sha256").open("x") as f:
    f.write(hashlib.sha256(token.encode()).hexdigest())
PY
fi
