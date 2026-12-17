"""Build the ignored local XcodeGen spec, without editing the public template."""
import argparse
from pathlib import Path
import re
import shlex
import subprocess

ROOT = Path(__file__).resolve().parents[1]
HOST = "dictation.example.invalid"
BUNDLE = "org.example.hushtype"
VERSION = r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)"
BUILD = r"[1-9][0-9]*"


def is_domain(value):
    labels = value.split(".")
    return (len(value) <= 253 and len(labels) >= 2 and not labels[-1].isdigit()
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                    for part in labels))


def write_spec(output, spec):
    if output.is_symlink():
        raise ValueError("output must not be a symbolic link")
    target = output.resolve()
    root = ROOT.resolve()
    if target == root / "project.yml":
        raise ValueError("output must not overwrite the source template")
    prefix = Path(*target.parts[:len(root.parts)])
    inside_repo = prefix == root or (str(prefix).casefold() == str(root).casefold() and prefix.samefile(root))
    if inside_repo and target != prefix:
        relative = target.relative_to(prefix)
        if relative.parts[0].casefold() == ".git":
            raise ValueError("output must not overwrite repository metadata")
        tracked = subprocess.run(["git", "ls-files", "-z", "--", f":(literal,icase){relative}"],
                                 cwd=root, capture_output=True)
        if tracked.returncode and ((root / ".git").exists() or b"not a git repository" not in tracked.stderr):
            raise ValueError("could not check whether output is tracked by Git")
        if tracked.stdout:
            raise ValueError("output must not overwrite a tracked repository file")
    if target.is_file() and target.stat().st_nlink > 1:
        raise ValueError("output must not overwrite a hard-linked file")
    target.write_text(spec, encoding="utf-8")


def main():
    options = argparse.ArgumentParser(description=__doc__)
    options.add_argument("--bundle-id", required=True, help="App ID, e.g. org.example.hushtype")
    options.add_argument("--team", required=True, help="Apple development team ID")
    hosts = options.add_mutually_exclusive_group()
    hosts.add_argument("--host", help="Private pairing hostname. Omit for local-only, Feishu or invitation access.")
    hosts.add_argument("--enterprise-host", help="Lock both apps to Feishu login at this HTTPS hostname.")
    hosts.add_argument("--public-release", action="store_true", help="Build without private pairing or ATS exceptions")
    options.add_argument("--version", help="Marketing version in X.Y.Z form")
    options.add_argument("--build", help="Positive build number")
    options.add_argument("--enable-direct", action="store_true", help="Enable the private direct-listening configuration")
    options.add_argument("--output", type=Path, default=ROOT / "project.local.yml", help="Output XcodeGen spec")
    args = options.parse_args()
    if not is_domain(args.bundle_id.lower()) or args.bundle_id.lower() == BUNDLE:
        options.error("use your own reverse-DNS bundle identifier")
    if not re.fullmatch(r"[A-Z0-9]{10}", args.team):
        options.error("team ID must be 10 uppercase letters or digits")
    if args.version is not None and not re.fullmatch(VERSION, args.version):
        options.error("version must be X.Y.Z without leading zeroes")
    if args.build is not None and not re.fullmatch(BUILD, args.build):
        options.error("build must be a positive integer without leading zeroes")
    if args.enable_direct and not args.host:
        options.error("--enable-direct requires --host")
    if args.host is not None:
        if not is_domain(args.host) or args.host.endswith(".invalid"):
            options.error("expected a lowercase private DNS hostname, without a URL scheme or port")
        if not (ROOT / "Resources/public.cer").is_file():
            options.error("verify and install the gateway certificate as Resources/public.cer first")
    spec = (ROOT / "project.yml").read_text()
    team_pattern = r'^    DEVELOPMENT_TEAM: ""$'
    spec, team_count = re.subn(team_pattern, f'    DEVELOPMENT_TEAM: "{args.team}"', spec, flags=re.MULTILINE)
    if team_count != 1 or len(re.findall(r"(?m)^\s*DEVELOPMENT_TEAM:", spec)) != 1:
        options.error("expected one empty DEVELOPMENT_TEAM placeholder in project.yml")
    spec, bundle_count = re.subn(rf"(?<![\w.-]){re.escape(BUNDLE)}(?=[.\s\"']|$)", args.bundle_id, spec)
    if bundle_count != 11:
        options.error("expected 11 bundle identifier placeholders in project.yml")
    for key, value in (("MARKETING_VERSION", args.version), ("CURRENT_PROJECT_VERSION", args.build)):
        if value is not None:
            spec, count = re.subn(rf"^    {key}: [^\n]+$", f"    {key}: {value}", spec, flags=re.MULTILINE)
            if count != 1:
                options.error(f"expected one base {key} setting")
    if args.host is not None:
        spec = spec.replace(HOST, args.host)
    if args.enable_direct:
        phone, keyboard, activity = re.search(
            r"(  HushPhone:\n.*?)(  HushKeyboard:\n.*?)(  HushActivity:\n.*)",
            spec, re.DOTALL,
        ).groups()
        transport = re.search(r"        HushHost:.*?        NSLocalNetworkUsageDescription:[^\n]+\n",
                              phone, re.DOTALL).group()
        phone = phone.replace("    settings:\n      base:\n",
                              '    settings:\n      base:\n        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) HUSH_DIRECT"\n', 1)
        keyboard = keyboard.replace("    settings:\n      base:\n",
                                    '    settings:\n      base:\n        SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited) HUSH_DIRECT HUSH_KEYBOARD"\n', 1)
        keyboard = keyboard.replace("        NSExtension:\n",
                                    "        NSMicrophoneUsageDescription: 仅在你点按键盘听写时录音。\n"
                                    + transport + "        NSExtension:\n", 1)
        spec = spec.split("  HushPhone:\n", 1)[0] + phone + keyboard + activity
    if args.public_release:
        if (ROOT / "Resources/public.cer").exists():
            options.error("release must not contain a private pairing certificate")
        spec, count = re.subn(r"^        HushHost: .*?^        NSLocalNetworkUsageDescription:[^\n]*\n",
                              "", spec, flags=re.MULTILINE | re.DOTALL)
        if count != 2 or HOST in spec:
            options.error("unexpected public pairing configuration")
    if args.enterprise_host is not None:
        host = args.enterprise_host
        if not is_domain(host) or host.endswith(".invalid") or not re.fullmatch(r"[a-z]{2,63}", host.split(".")[-1]):
            options.error("expected a lowercase enterprise DNS hostname without a scheme, port or path")
        if (ROOT / "Resources/public.cer").exists():
            options.error("use a clean checkout without the private pairing certificate for enterprise builds")
        # Replace both private connection blocks, including their ATS exceptions.
        spec, count = re.subn(r"^        HushHost: .*?^        NSLocalNetworkUsageDescription:[^\n]*",
                              f'        HushEnterpriseHost: "{host}"', spec, flags=re.MULTILINE | re.DOTALL)
        if count != 2 or HOST in spec:
            options.error("expected one private connection block for each host app")
    try:
        write_spec(args.output, spec)
    except (OSError, RuntimeError, ValueError) as error:
        options.error(f"cannot write output spec: {error}")
    output = "project.local.yml" if args.output == ROOT / "project.local.yml" else str(args.output)
    print(f"Created {output}. Run: xcodegen generate --spec {shlex.quote(output)}")


if __name__ == "__main__":
    main()
