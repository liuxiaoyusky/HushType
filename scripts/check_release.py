"""Check public source, XcodeGen configuration and Apple release bundles."""
import argparse
from ipaddress import IPv6Address
import json
import mmap
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from xml.parsers.expat import ExpatError

if __package__:
    from .configure import BUILD, HOST, ROOT, VERSION, is_domain
else:
    from configure import BUILD, HOST, ROOT, VERSION, is_domain

TARGETS = {"HushMac": ".mac", "HushPhone": "", "HushKeyboard": ".keyboard", "HushActivity": ".activity"}
DIRECT = rb"\bHUSH_(?:DIRECT|KEYBOARD)\b"
DIRECT_FILES = {"directmic.html", "microphonecheck.html"}
SECRET_SUFFIXES = {".cer", ".crt", ".der", ".env", ".jks", ".key", ".keystore", ".p8", ".p12", ".pfx",
                   ".pem", ".mobileprovision", ".provisionprofile", ".onetime"}
SOURCE_OUTPUTS = {".git", ".build", ".venv", "__pycache__", "DerivedData", ".DS_Store"}
BUILD_SUFFIXES = {".app", ".dmg", ".xcarchive", ".xcodeproj", ".xcresult", ".ipa"}
FIRST_PARTY = {"Mac", "iOS", "Shared", "Keyboard", "Island", "PhoneBridge"}
PUBLIC_APP_DOMAINS = {"accounts.feishu.cn", "huggingface.co", "www.apple.com"}
REVERSE_DNS_PREFIXES = ("com.apple.", "com.skyliu.", "com.electron.", "com.larksuite.", "com.tencent.",
                        "org.example.", "org.hushtype.", "org.nspasteboard.")
FILE_EXTENSIONS = {"csv", "html", "jpeg", "jpg", "json", "md", "onnx", "onetime", "pdf", "plist", "png",
                   "strings", "swift", "txt", "wav", "xcprivacy", "yaml", "yml"}
# Dotted asset names and accessibility or notification identifiers in first-party Swift.
SWIFT_NON_HOST_NAMES = {
    "arrow.clockwise", "arrow.down.circle", "arrow.up.forward.app", "arrow.up.left", "arrow.uturn.backward",
    "checkmark.circle.fill", "checkmark.shield.fill", "chevron.right", "clock.arrow.circlepath",
    "delete.left", "doc.on.doc", "lock.fill", "lock.open", "lock.shield", "lock.shield.fill",
    "mic.fill", "mic.slash", "mic.slash.fill", "person.badge.plus", "questionmark.circle",
    "stop.fill", "text.alignleft", "text.cursor", "waveform.circle.fill", "xmark.circle.fill",
    "hush.draftcontext", "hush.finalcaption", "hush.microphone", "hush.preview", "hush.returnduration",
    "hush.standbyduration", "hushtype.endlivedictation", "hushtype.networkstate",
}
LOCAL_NAME = re.compile(rb"\b(?:[a-z0-9-]+\.)+(?:ts\.net|local|internal|lan|home\.arpa)(?![a-z0-9-]|\.[a-z0-9])", re.I)
TAILSCALE_PATH = re.compile(rb"\b(?:[a-z0-9-]+\.)+ts\.net(?=[./]|$)", re.I)
IPV4 = re.compile(rb"(?<![0-9.])(?:0{0,3}[0-9]{1,3}\.){3}0{0,3}[0-9]{1,3}(?![0-9]|\.[0-9])")
IPV6 = re.compile(rb"(?<![a-z0-9_:])(?:[0-9a-f]{0,4}:){2,7}[0-9a-f]{0,4}(?![a-z0-9_:])", re.I)
APP_URL = re.compile(rb'\b(?:https?|wss?)://([a-zA-Z0-9.-]+)', re.I)
SWIFT_STRING = re.compile(rb'"([^"\\\r\n]*(?:\\.[^"\\\r\n]*)*)"')
DEVICE = re.compile(r"/dev/disk[0-9]+(?:s[0-9]+)?")
HOST_SETTING = re.compile(rb'^\s*(?:Hush(?:Enterprise)?Host|HUSH_HOST)\s*[:=]\s*["\']?([^\s"\']+)', re.M)
ATS_SETTING = re.compile(r"""(?m)^[ \t]*["']?(?:NSAppTransportSecurity|NSExceptionDomains)["']?[ \t]*:""")
TEMPLATE_ATS = (
    f"        NSAppTransportSecurity:\n"
    f"          NSExceptionDomains:\n"
    f"            {HOST}:\n"
    "              NSExceptionAllowsInsecureHTTPLoads: true\n"
    "              NSExceptionMinimumTLSVersion: TLSv1.3\n"
)
LOOPBACK = ".".join(("127", "0", "0", "1"))
RELAY_EXAMPLE = ".".join(("100", "64", "0", "42"))
# The public package uses Ollama on the Mac. Source additionally includes local
# health checks, test servers and fixed Compose example subnets.
SOURCE_LOOPBACK = {
    "README.md", "docs/ACCESS.md", "server/compose.yaml", "server/home.py",
    "server/member.nginx.conf", "server/member.stream.conf", "tests/MacAccessProbe.swift",
    "tests/MacFallbackProbe.swift", "tests/MacStreamProbe.swift", "tests/check_mac.sh",
    "tests/check_stream.py", "tests/smoke_access.py", "tests/smoke_member_models.py",
    "tests/test_editing.py", "tests/test_offline.py",
}
COMPOSE_EXAMPLES = {
    "server/compose.yaml": {("244", "0"), ("244", "10")},
    "server/compose.access.yaml": {("245", "0"), ("245", "10"), ("246", "0"), ("246", "10")},
    "docs/SELF_HOSTING.md": {("244", "10")},
    "docs/ACCESS.md": {("245", "10"), ("246", "10")},
}


def reserved_domain(host):
    return host == HOST or any(host == name or host.endswith("." + name)
                               for name in ("example.com", "example.org", "example.net", "example.test"))


def ipv4_rule(value):
    a, b, c, d = map(int, value.split(b"."))
    if max(a, b, c, d) > 255:
        return None
    if a == 127:
        return "loopback-test-endpoint"
    if (a == 10 or a == 172 and 16 <= b <= 31 or (a, b) in {(192, 168), (169, 254)}
            or a == 100 and 64 <= b <= 127):
        return "private-ip"
    return None


def ipv6_rule(value):
    try:
        address = IPv6Address(value.decode("ascii"))
    except ValueError:
        return None
    if address.is_loopback:
        return "loopback-test-endpoint"
    if address.is_link_local or address.packed[0] & 0xfe == 0xfc:
        return "private-ip"
    return None


def source_output(name):
    return name in SOURCE_OUTPUTS or name.startswith(".build-") or Path(name).suffix.lower() in BUILD_SUFFIXES


def hardcoded_swift_host(data):
    for match in APP_URL.finditer(data):
        host = match[1].decode("ascii").lower()
        if host not in PUBLIC_APP_DOMAINS and not reserved_domain(host):
            return True
    for match in SWIFT_STRING.finditer(data):
        host = match[1].decode("ascii", errors="replace").lower()
        suffix = host.rsplit(".", 1)[-1]
        if (is_domain(host) and re.fullmatch(r"(?:[a-z]{2,63}|xn--[a-z0-9-]+)", suffix)
                and host not in PUBLIC_APP_DOMAINS | SWIFT_NON_HOST_NAMES and not reserved_domain(host)
                and not host.startswith(REVERSE_DNS_PREFIXES) and suffix not in FILE_EXTENSIONS):
            return True
    return False


def project_value(source, key):
    matches = re.findall(rf"""(?m)^[ \t]*["']?{key}["']?[ \t]*:[ \t]*([^\n]+)$""", source)
    if len(matches) != 1:
        raise ValueError(f"expected exactly one {key}")
    return matches[0].strip().strip("\"'")


class ReleaseCheck:
    def __init__(self, teams=(), hosts=()):
        self.issues = []
        self.forbidden = [
            (re.compile(rb"(?<![A-Za-z0-9])" + re.escape(team.encode("ascii")) + rb"(?![A-Za-z0-9])"),
             "forbidden-team") for team in teams
        ] + [
            (re.compile(rb"(?<![a-z0-9-])" + re.escape(host.encode("ascii")) + rb"(?![a-z0-9-]|\.[a-z0-9])", re.I),
             "forbidden-host") for host in hosts
        ]

    def report(self, scope, path, rule):
        redacted = path.encode("utf-8")
        for pattern in [*(pattern for pattern, _ in self.forbidden), LOCAL_NAME, TAILSCALE_PATH]:
            redacted = pattern.sub(b"[redacted]", redacted)
        for pattern, classify in ((IPV4, ipv4_rule), (IPV6, ipv6_rule)):
            redacted = pattern.sub(lambda match: b"[redacted]" if classify(match[0]) else match[0], redacted)
        self.issues.append({"scope": scope, "path": redacted.decode("utf-8"), "rule": rule})

    def scan_bytes(self, scope, path, data):
        rules = [
            (LOCAL_NAME, "private-domain"), (re.compile(rb"sim" rb"input", re.I), "test-stub"),
            (re.compile(rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----"), "private-key"),
            (re.compile(rb"-----BEGIN CERTI" rb"FICATE-----"), "certificate-content"),
            *self.forbidden,
        ]
        if not (scope == "source" and path == "scripts/configure.py"):
            rules.append((re.compile(DIRECT), "direct-flag"))
        for pattern, rule in rules:
            if pattern.search(data):
                self.report(scope, path, rule)
        ip_issues = set()
        for pattern, classify in ((IPV4, ipv4_rule), (IPV6, ipv6_rule)):
            for match in pattern.finditer(data):
                rule = classify(match[0])
                if not rule or rule in ip_issues:
                    continue
                ip = match[0].decode("ascii")
                if ip == LOOPBACK and (
                    scope == "source" and path in SOURCE_LOOPBACK | {"processing/offline.py"}
                    or scope != "source" and ("/" + path).endswith("/Contents/Resources/processing/offline.py")
                    or scope != "source" and "/Contents/Resources/runtime/lib/python3.12/" in "/" + path
                ):
                    continue
                if (scope == "source" and ip.startswith("172.29.")
                        and tuple(ip.split(".")[2:]) in COMPOSE_EXAMPLES.get(path, ())):
                    continue
                if scope == "source" and path == "docs/SELF_HOSTING.md" and ip == RELAY_EXAMPLE:
                    continue
                ip_issues.add(rule)
                self.report(scope, path, rule)
        for match in HOST_SETTING.finditer(data):
            host = match[1].decode("ascii", errors="replace")
            if not (scope == "source" and path == "project.yml" and host == HOST):
                self.report(scope, path, "hardcoded-host")
                break
        if (scope == "source" and path.split("/", 1)[0] in FIRST_PARTY and path.endswith(".swift")
                and hardcoded_swift_host(data)):
            self.report(scope, path, "hardcoded-host")

    def scan_plist(self, scope, path, value):
        if isinstance(value, dict):
            if value.keys() & {"NSAppTransportSecurity", "NSExceptionDomains"}:
                self.report(scope, path, "ats-exception")
            if value.keys() & {"HushHost", "HushEnterpriseHost"}:
                self.report(scope, path, "hardcoded-host")
            for key, item in value.items():
                self.scan_plist(scope, path, key)
                self.scan_plist(scope, path, item)
        elif isinstance(value, list):
            for item in value:
                self.scan_plist(scope, path, item)
        elif isinstance(value, str):
            self.scan_bytes(scope, path, value.encode("utf-8"))

    def scan_tree(self, root, scope, allow_applications_link=False):
        def inspect(relative, entry):
            name = entry.name.lower()
            if name in {".secrets", ".env"} or name.startswith(".env.") or entry.suffix.lower() in SECRET_SUFFIXES:
                self.report(scope, relative, "certificate-or-secret-path")
                return False
            if name in DIRECT_FILES:
                self.report(scope, relative, "direct-resource")
                return False
            if TAILSCALE_PATH.search(relative.encode("utf-8")):
                self.report(scope, relative, "private-domain")
            self.scan_bytes(scope, relative, relative.encode("utf-8"))
            if entry.is_symlink():
                if allow_applications_link and relative == "Applications" and os.readlink(entry) == "/Applications":
                    return False
                # In-tree targets are scanned at their real paths.
                try:
                    target = entry.resolve(strict=True)
                    relative_target = target.relative_to(root.resolve())
                    if scope == "source" and source_output(relative_target.parts[0]):
                        raise ValueError
                except (OSError, ValueError, RuntimeError, IndexError):
                    self.report(scope, relative, "unsafe-symlink")
                return False
            return True

        def unreadable(_error):
            self.report(scope, ".", "unreadable-directory")

        for folder, dirs, files in os.walk(root, onerror=unreadable):
            for name in sorted(dirs + files):
                entry = Path(folder) / name
                relative = entry.relative_to(root).as_posix()
                if scope == "source" and folder == str(root) and source_output(name):
                    if name in dirs:
                        dirs.remove(name)
                    continue
                if not inspect(relative, entry):
                    if name in dirs:
                        dirs.remove(name)
                    continue
                if name in dirs:
                    continue
                if not entry.is_file():
                    self.report(scope, relative, "unsupported-file")
                    continue
                try:
                    with entry.open("rb") as stream:
                        if entry.stat().st_size:
                            with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
                                self.scan_bytes(scope, relative, data)
                                if entry.suffix.lower() in {".plist", ".xcprivacy", ".entitlements"} or data[:8] == b"bplist00":
                                    self.scan_plist(scope, relative, plistlib.loads(data[:]))
                                if entry.suffix in {".yml", ".yaml"}:
                                    source = data[:].decode("utf-8")
                                    if scope == "source" and relative == "project.yml":
                                        source = source.replace(TEMPLATE_ATS, "")
                                    if ATS_SETTING.search(source):
                                        self.report(scope, relative, "ats-exception")
                except (OSError, ValueError, OverflowError, plistlib.InvalidFileException, ExpatError):
                    self.report(scope, relative, "unreadable-file")
            dirs.sort()

    def project(self, path, scope):
        try:
            source = path.read_text(encoding="utf-8")
            version = project_value(source, "MARKETING_VERSION")
            build = project_value(source, "CURRENT_PROJECT_VERSION")
            bundle = project_value(source, "bundleIdPrefix")
            if not re.fullmatch(VERSION, version) or not re.fullmatch(BUILD, build) or not is_domain(bundle.lower()):
                raise ValueError
            if re.search(r"""(?m)^[ \t]*["']?(?:MARKETING_VERSION|CURRENT_PROJECT_VERSION|PRODUCT_BUNDLE_IDENTIFIER)\[""",
                         source):
                self.report(scope, path.name, "conditional-metadata-override")
            if scope == "source" and project_value(source, "DEVELOPMENT_TEAM"):
                self.report(scope, path.name, "hardcoded-team")
        except (OSError, ValueError):
            self.report(scope, path.name, "invalid-project-settings")
            return None
        targets = re.split(r"(?m)^  (\w+):\n", source.partition("\ntargets:\n")[2].partition("\nschemes:\n")[0])
        for target, suffix in TARGETS.items():
            indices = [i for i in range(1, len(targets) - 1, 2) if targets[i] == target]
            if len(indices) != 1:
                self.report(scope, path.name, f"{target}-missing-or-duplicate")
                continue
            block = targets[indices[0] + 1]
            for key, settings, rule in (
                ("PRODUCT_BUNDLE_IDENTIFIER", {bundle + suffix}, "bundle-id"),
                ("CFBundleVersion", {build, "$(CURRENT_PROJECT_VERSION)"}, "build"),
                ("CFBundleShortVersionString", {version, "$(MARKETING_VERSION)"}, "version"),
            ):
                try:
                    valid = project_value(block, key) in settings
                except ValueError:
                    valid = False
                if not valid:
                    self.report(scope, path.name, f"{target}-{rule}")
            if re.search(r"(?m)^\s*CFBundleIdentifier\s*:", block):
                self.report(scope, path.name, f"{target}-bundle-id-override")
        return version, build, bundle

    def plist(self, path, root, scope):
        relative = path.relative_to(root).as_posix()
        try:
            path.resolve().relative_to(root.resolve())
            value = plistlib.loads(path.read_bytes())
            if isinstance(value, dict):
                return value
        except (OSError, ValueError, OverflowError, plistlib.InvalidFileException, ExpatError):
            pass
        self.report(scope, relative, "invalid-info-plist")
        return {}

    def bundle(self, app, root, scope, platform, metadata):
        version, build, prefix = metadata
        paths = [(app / "Contents/Info.plist", ".mac")] if platform == "mac" else [(app / "Info.plist", "")]
        if platform == "ios":
            extensions = sorted((app / "PlugIns").glob("*.appex"))
            found = {}
            for extension in extensions:
                file = extension / "Info.plist"
                identifier = self.plist(file, root, scope).get("CFBundleIdentifier")
                suffix = next((suffix for suffix in (".keyboard", ".activity") if identifier == prefix + suffix), None)
                if suffix is None or suffix in found:
                    self.report(scope, file.relative_to(root).as_posix(), "unexpected-extension-bundle-id")
                else:
                    found[suffix] = file
                    paths.append((file, suffix))
            if set(found) != {".keyboard", ".activity"}:
                self.report(scope, app.relative_to(root).as_posix(), "missing-ios-extensions")
        for path, suffix in paths:
            actual = self.plist(path, root, scope)
            for key, expected, rule in (
                ("CFBundleIdentifier", prefix + suffix, "bundle-id"),
                ("CFBundleVersion", build, "build"),
                ("CFBundleShortVersionString", version, "version"),
            ):
                if actual.get(key) != expected:
                    self.report(scope, path.relative_to(root).as_posix(), f"bundle-{rule}")
        return prefix + paths[0][1]

    def applications(self, root, directory, scope, metadata, mac_only=False):
        try:
            directory.resolve().relative_to(root.resolve())
        except (OSError, ValueError, RuntimeError):
            self.report(scope, directory.relative_to(root).as_posix(), "unsafe-app-directory")
            return None, None
        apps = sorted(directory.glob("*.app"))
        if len(apps) != 1 or apps[0].is_symlink() or not apps[0].is_dir():
            self.report(scope, directory.relative_to(root).as_posix(), "expected-one-app")
            return None, None
        app = apps[0]
        platform = "mac" if mac_only or (app / "Contents").is_dir() else "ios"
        return app, self.bundle(app, root, scope, platform, metadata)

    def disk_image(self, path, metadata):
        mount = Path(tempfile.mkdtemp(prefix="hush-release-")).resolve()
        device = None
        try:
            result = subprocess.run(
                ["hdiutil", "attach", "-readonly", "-nomount", "-plist", str(path.resolve())],
                capture_output=True,
            )
            try:
                entities = plistlib.loads(result.stdout)["system-entities"]
                if not isinstance(entities, list):
                    raise ValueError("invalid disk image entities")
            except (ValueError, TypeError, KeyError, plistlib.InvalidFileException, ExpatError):
                # A truncated reply can still name the device already attached by hdiutil.
                if b"<key>mount-point</key>" not in result.stdout:
                    entry = re.search(rb"<key>\s*dev-entry\s*</key>\s*<string>(/dev/disk[0-9]+(?:s[0-9]+)?)</string>",
                                      result.stdout)
                    if entry:
                        device = entry[1].decode("ascii")
                raise
            entries = [entity for entity in entities if isinstance(entity, dict)]
            entities_with_device = [entity for entity in entries if isinstance(entity.get("dev-entry"), str)
                                    and DEVICE.fullmatch(entity["dev-entry"])]
            if any(entity.get("mount-point") for entity in entries):
                self.report("dmg", ".", "dmg-already-mounted")
                return
            if entities_with_device:
                device = next((entity["dev-entry"] for entity in entities_with_device
                               if entity.get("content-hint") == "GUID_partition_scheme"),
                              entities_with_device[0]["dev-entry"])
            result.check_returncode()
            if (len(entries) != len(entities)
                    or any(entity.get("potentially-mountable") and entity not in entities_with_device for entity in entries)):
                raise ValueError("invalid disk image volume entry")
            volumes = [entity["dev-entry"] for entity in entities_with_device if entity.get("potentially-mountable")]
            if len(volumes) != 1:
                self.report("dmg", ".", "unexpected-dmg-volumes")
                return
            subprocess.run(
                ["diskutil", "mount", "readOnly", "nobrowse", "-mountPoint", str(mount), volumes[0]],
                check=True, capture_output=True,
            )
            self.scan_tree(mount, "dmg", allow_applications_link=True)
            self.applications(mount, mount, "dmg", metadata, mac_only=True)
        except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException, ExpatError,
                subprocess.CalledProcessError):
            self.report("dmg", ".", "cannot-inspect-dmg")
        finally:
            if device:
                try:
                    detached = subprocess.run(["hdiutil", "detach", device], capture_output=True).returncode == 0
                    if not detached:
                        detached = subprocess.run(["hdiutil", "detach", "-force", device], capture_output=True).returncode == 0
                except OSError:
                    detached = False
                if not detached:
                    self.report("dmg", ".", "cannot-detach-dmg")
            try:
                mount.rmdir()
            except OSError:
                self.report("dmg", ".", "cannot-clean-mount-directory")

    def artifact(self, path, scope, metadata):
        suffix = {"app": ".app", "archive": ".xcarchive", "dmg": ".dmg"}[scope]
        if path.suffix != suffix or not (path.is_file() if scope == "dmg" else path.is_dir()) or path.is_symlink():
            self.report(scope, ".", "missing-or-invalid-artifact")
            return
        if scope == "dmg":
            self.disk_image(path, metadata)
            return
        self.scan_tree(path, scope)
        if scope == "app":
            self.bundle(path, path, scope, "mac" if (path / "Contents").is_dir() else "ios", metadata)
        else:
            app, identifier = self.applications(path, path / "Products/Applications", scope, metadata)
            info = self.plist(path / "Info.plist", path, scope)
            properties = info.get("ApplicationProperties")
            if app is not None:
                version, build, _ = metadata
                expected = {"CFBundleIdentifier": identifier, "CFBundleVersion": build,
                            "CFBundleShortVersionString": version, "ApplicationPath": f"Applications/{app.name}"}
                if not isinstance(properties, dict) or any(properties.get(key) != value for key, value in expected.items()):
                    self.report(scope, "Info.plist", "archive-metadata")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT, help="Source checkout")
    parser.add_argument("--config", type=Path, help="Defaults to project.local.yml in the checkout when present")
    parser.add_argument("--version")
    parser.add_argument("--forbid-team", action="append", default=[])
    parser.add_argument("--forbid-host", action="append", default=[])
    for artifact in ("app", "dmg", "archive"):
        parser.add_argument(f"--{artifact}", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    if args.version is not None and not re.fullmatch(VERSION, args.version):
        parser.error("--version must be X.Y.Z")
    if any(not re.fullmatch(r"[A-Z0-9]{10}", team) for team in args.forbid_team):
        parser.error("--forbid-team expects 10 uppercase letters or digits")
    if any(not is_domain(host.lower()) for host in args.forbid_host):
        parser.error("--forbid-host expects a DNS name")
    check = ReleaseCheck(args.forbid_team, args.forbid_host)
    check.scan_tree(args.root, "source")
    metadata = check.project(args.root / "project.yml", "source")
    config = args.config or args.root / "project.local.yml"
    if args.config or config.exists() or config.is_symlink():
        try:
            if config.is_symlink():
                raise ValueError
            data = config.read_bytes()
            check.scan_bytes("config", "project.local.yml", data)
            if ATS_SETTING.search(data.decode("utf-8")):
                check.report("config", "project.local.yml", "ats-exception")
            metadata = check.project(config, "config")
        except (OSError, ValueError):
            check.report("config", "project.local.yml", "invalid-project-settings")
            metadata = None
    if args.version:
        if metadata and metadata[0] != args.version:
            check.report("config" if config.exists() else "source", config.name if config.exists() else "project.yml",
                         "marketing-version-mismatch")
        try:
            title = (args.root / "docs/RELEASE.md").read_text(encoding="utf-8").splitlines()[0]
        except (OSError, ValueError, IndexError):
            title = ""
        if title != f"# 轻声 {args.version}":
            check.report("source", "docs/RELEASE.md", "release-document-version")
    for artifact in ("app", "dmg", "archive"):
        path = getattr(args, artifact)
        if path is not None and metadata is not None:
            check.artifact(path, artifact, metadata)
    issues = sorted({(issue["scope"], issue["path"], issue["rule"]) for issue in check.issues})
    if args.json:
        print(json.dumps({"ok": not issues, "issues": [
            {"scope": scope, "path": path, "rule": rule} for scope, path, rule in issues
        ]}, ensure_ascii=False, sort_keys=True))
    elif issues:
        for scope, path, rule in issues:
            print(f"{scope} {path} {rule}")
    else:
        print("Public release checks passed.")
    return int(bool(issues))


if __name__ == "__main__":
    raise SystemExit(main())
