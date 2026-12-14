"""Build the ignored local XcodeGen spec, without editing the public template."""
import argparse
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
HOST = "dictation.example.invalid"
BUNDLE = "org.example.hushtype"


def is_domain(value):
    labels = value.split(".")
    return (len(value) <= 253 and len(labels) >= 2 and not labels[-1].isdigit()
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                    for part in labels))


def main():
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("--bundle-id", required=True, help="App ID, e.g. org.example.hushtype")
    options.add_argument("--team", required=True, help="Apple development team ID")
    options.add_argument("--host", help="Private pairing hostname. Omit for local-only, Feishu or invitation access.")
    args = options.parse_args()
    if not is_domain(args.bundle_id.lower()) or args.bundle_id.lower() == BUNDLE:
        options.error("use your own reverse-DNS bundle identifier")
    if not re.fullmatch(r"[A-Z0-9]{10}", args.team):
        options.error("team ID must be 10 uppercase letters or digits")
    if args.host:
        if not is_domain(args.host) or args.host.endswith(".invalid"):
            options.error("expected a lowercase private DNS hostname, without a URL scheme or port")
        if not (ROOT / "Resources/public.cer").is_file():
            options.error("verify and install the gateway certificate as Resources/public.cer first")
    spec = (ROOT / "project.yml").read_text()
    spec = spec.replace(BUNDLE, args.bundle_id).replace('DEVELOPMENT_TEAM: ""', "DEVELOPMENT_TEAM: " + '"' + args.team + '"')
    if args.host:
        spec = spec.replace(HOST, args.host)
    (ROOT / "project.local.yml").write_text(spec)
    print("Created project.local.yml. Run: xcodegen generate --spec project.local.yml")


if __name__ == "__main__":
    main()
