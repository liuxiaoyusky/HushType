import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from unittest.mock import patch

from scripts import check_release, release, update_site

ROOT = release.ROOT
TEAM = "123456789A"
BUNDLE = "org.example.hushtype.release"
REPO = "liuxiaoyusky/HushType"
VERSION = "1.1.0"
TESTFLIGHT = "https://testflight.apple.com/join/Example1"


def write_plist(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))


class ReleaseToolsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.temp = Path(temp.name)

    def cli(self, script, *args, ok=True):
        command = [sys.executable, "-B", str(ROOT / "scripts" / f"{script}.py"), *map(str, args)]
        result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return result

    def create_manifest(self, version=VERSION, date="2026-12-16", size=1_500_000, status="preparing",
                        link=None, receipt=None, allow=True, ok=True, dmg=None):
        if dmg is None:
            dmg = self.temp / f"HushType-{version}.dmg"
            with dmg.open("wb") as stream:
                stream.truncate(size)
        out = self.temp / f"manifest-{version}.json"
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        args = ["--version", version, "--commit", commit, "--dmg", dmg,
                "--iphone-status", status, "--repo", REPO, "--date", date,
                "--out", out, "--status-md", self.temp / "STATUS.md"]
        if receipt is not None:
            notary = self.temp / "notary.json"
            notary.write_text(json.dumps(receipt), encoding="utf-8")
            args += ["--notary", notary]
        if link is not None:
            args += ["--testflight-url", link]
        if allow:
            args.append("--allow-unnotarized")
        result = self.cli("release", "manifest", *args, ok=ok)
        return (out, dmg) if ok else result


class PublicGateTests(ReleaseToolsTest):
    def setUp(self):
        super().setUp()
        self.source = self.temp / "source"
        (self.source / "docs").mkdir(parents=True)
        shutil.copyfile(ROOT / "project.yml", self.source / "project.yml")
        (self.source / "docs/RELEASE.md").write_text(f"# 轻声 {VERSION}\n", encoding="utf-8")
        self.config = self.source / "project.local.yml"
        self.cli("configure", "--team", TEAM, "--bundle-id", BUNDLE, "--public-release",
                 "--version", VERSION, "--build", "2", "--output", self.config)

    def gate(self, *args, rule=None, scope=None):
        result = self.cli("check_release", "--root", self.source, "--version", VERSION, "--json",
                          *args, ok=rule is None)
        report = json.loads(result.stdout)
        self.assertEqual(report["ok"], rule is None)
        if rule:
            self.assertTrue(any(item["rule"] == rule and (scope is None or item["scope"] == scope)
                                for item in report["issues"]), report)
        return result.stdout

    def test_clean_source_and_public_config(self):
        self.assertEqual(json.loads(self.gate())["issues"], [])

    def test_path_and_content_injections(self):
        cases = [
            ("Resources/public.cer", "", "certificate-or-secret-path"),
            ("Config/.secrets/device", "", "certificate-or-secret-path"),
            ("credentials/fixture.key", "", "certificate-or-secret-path"),
            ("credentials/fixture.p12", "", "certificate-or-secret-path"),
            ("credentials/fixture.CRT", "", "certificate-or-secret-path"),
            ("credentials/fixture.der", "", "certificate-or-secret-path"),
            ("credentials/fixture.jks", "", "certificate-or-secret-path"),
            ("credentials/fixture.keystore", "", "certificate-or-secret-path"),
            ("credentials/fixture.env", "", "certificate-or-secret-path"),
            ("credentials/.env", "", "certificate-or-secret-path"),
            ("credentials/.env.production", "", "certificate-or-secret-path"),
            ("fixture.mobileprovision", "", "certificate-or-secret-path"),
            ("scratch.txt", "-----BEGIN " + "OPENSSH PRIVATE KEY-----", "private-key"),
            ("scratch.txt", "-----BEGIN " + "CERTIFICATE-----", "certificate-content"),
            ("scratch.txt", "mock.voice." + "ts." + "net", "private-domain"),
            ("mock.voice." + "ts." + "net.txt", "", "private-domain"),
            ("scratch.txt", ".".join(("10", "1", "9", "133")), "private-ip"),
            ("scratch.txt", ".".join(("172", "26", "0", "10")), "private-ip"),
            ("scratch.txt", ".".join(("192", "168", "4", "7")), "private-ip"),
            ("scratch.txt", ".".join(("127", "0", "0", "1")), "loopback-test-endpoint"),
            ("scratch.txt", ".".join(("169", "254", "0", "1")), "private-ip"),
            ("scratch.txt", ".".join(("100", "64", "0", "1")), "private-ip"),
            ("scratch.txt", ".".join(("100", "127", "255", "254")), "private-ip"),
            ("scratch.txt", ".".join(("010", "0", "0", "1")), "private-ip"),
            ("scratch.txt", ".".join(("169", "254", "000", "1")), "private-ip"),
            ("scratch.txt", ".".join(("127", "000", "0", "1")), "loopback-test-endpoint"),
            ("scratch.txt", ":".join(("Fc00", "", "1")), "private-ip"),
            ("scratch.txt", ":".join(("fd10", "0", "0", "0", "0", "0", "0", "1")), "private-ip"),
            ("scratch.txt", ":".join(("FE80", "", "1")) + "%en0", "private-ip"),
            ("scratch.txt", ":".join(("febf", "", "1")), "private-ip"),
            ("scratch.txt", ":".join(("", "", "1")), "loopback-test-endpoint"),
            ("scratch.txt", ":".join(("0", "0", "0", "0", "0", "0", "0", "1")), "loopback-test-endpoint"),
            ("scratch.swift", "Sim" + "Input", "test-stub"),
            ("scratch.swift", "sim" + "input", "test-stub"),
            ("scratch.bin", "_$s8HushType8Sim" + "InputV", "test-stub"),
            ("Resources/" + "Direct" + "Mic.html", "", "direct-resource"),
            ("Resources/" + "Microphone" + "Check.html", "", "direct-resource"),
            ("Config/flags.txt", "HUSH_" + "DIRECT", "direct-flag"),
            ("Config/flags.txt", "HUSH_" + "KEYBOARD", "direct-flag"),
            ("Shared/Fixture.swift", 'let endpoint = "https://voice.example.edu"', "hardcoded-host"),
            ("Shared/Fixture.swift", 'let endpoint = "voice.example.edu"', "hardcoded-host"),
            ("Mac/Fixture.swift", 'let endpoint = "api.internal.co"', "hardcoded-host"),
            ("Config/Info.plist", plistlib.dumps({"NSAppTransportSecurity": {
                "NSExceptionDomains": {"voice.example.org": {"NSExceptionAllowsInsecureHTTPLoads": True}},
            }}), "ats-exception"),
        ]
        for path, value, rule in cases:
            with self.subTest(path=path, rule=rule):
                target = self.source / path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(value.encode("utf-8") if isinstance(value, str) else value)
                try:
                    output = self.gate(rule=rule, scope="source")
                    if isinstance(value, str) and value:
                        self.assertNotIn(value, output)
                    if rule == "private-domain":
                        self.assertNotIn("mock.voice", output)
                finally:
                    target.unlink()
                    if ".secrets" in target.parts:
                        target.parent.rmdir()

    def test_nested_build_directories_are_scanned(self):
        for name in (".build", ".git", "Fixture.app", "Fixture.xcarchive", "HushType.xcodeproj"):
            self.addCleanup(shutil.rmtree, self.source / name)
            root = self.source / name
            root.mkdir()
            (root / "fixture.key").touch()
        self.gate()
        for name in (".build", ".git", "Fixture.app", "Fixture.xcarchive", "HushType.xcodeproj"):
            nested = self.source / "Shared" / name
            nested.mkdir(parents=True)
            fixture = nested / "fixture.key"
            fixture.touch()
            with self.subTest(name=name):
                result = self.gate(rule="certificate-or-secret-path", scope="source")
                self.assertIn(f"Shared/{name}/fixture.key", result)
            fixture.unlink()

    def test_public_addresses_and_non_host_swift_strings(self):
        swift = self.source / "Shared/Fixture.swift"
        swift.parent.mkdir()
        swift.write_text("\n".join(
            f'let fixture{index} = "{token}"' for index, token in enumerate((
                "https://huggingface.co", "accounts.feishu.cn", "host.example.org",
                "com.apple.service", "com.skyliu.bundle", "org.example.test",
                "arrow.up.forward.app", "fixture.txt", "100.63.0.1", "100.128.0.1",
                "169.253.0.1", "2001:db8::1", "fe7f::1",
            ))
        ), encoding="utf-8")
        self.gate()

    def test_forbidden_identifiers_and_symlink(self):
        sensitive = self.source / "scratch.txt"
        sensitive.write_text(f"{TEAM} voice.example.org", encoding="utf-8")
        output = self.gate("--forbid-team", TEAM, "--forbid-host", "voice.example.org",
                           rule="forbidden-team", scope="source")
        self.assertIn("forbidden-host", output)
        self.assertNotIn(TEAM, output)
        self.assertNotIn("voice.example.org", output)
        sensitive.unlink()
        sensitive.symlink_to(self.temp)
        self.gate(rule="unsafe-symlink", scope="source")

    def test_bad_project_and_config_metadata(self):
        original = self.config.read_text(encoding="utf-8")
        tests = [
            ("MARKETING_VERSION: 1.1.0", "MARKETING_VERSION: 1.0.0", "marketing-version-mismatch"),
            ("CFBundleVersion: $(CURRENT_PROJECT_VERSION)", "CFBundleVersion: 99", "HushMac-build"),
            (f"PRODUCT_BUNDLE_IDENTIFIER: {BUNDLE}.activity", f"PRODUCT_BUNDLE_IDENTIFIER: {BUNDLE}.wrong",
             "HushActivity-bundle-id"),
            ("        NSExtension:\n", "        NSAppTransportSecurity:\n"
             "          NSExceptionDomains: {}\n        NSExtension:\n", "ats-exception"),
        ]
        for old, new, rule in tests:
            with self.subTest(rule=rule):
                self.config.write_text(original.replace(old, new, 1), encoding="utf-8")
                self.gate(rule=rule, scope="config")
        self.config.write_text(original, encoding="utf-8")
        external = self.temp / "external.yml"
        external.write_text(original.replace("CFBundleVersion: $(CURRENT_PROJECT_VERSION)",
                                             "CFBundleVersion: 3", 3), encoding="utf-8")
        self.gate("--config", external, rule="HushKeyboard-build", scope="config")
        (self.source / "docs/RELEASE.md").write_text("# 轻声 1.0.0\n", encoding="utf-8")
        self.gate(rule="release-document-version", scope="source")

    def make_app(self, path, mac=True):
        properties = {"CFBundleVersion": "2", "CFBundleShortVersionString": VERSION}
        if mac:
            write_plist(path / "Contents/Info.plist", dict(properties, CFBundleIdentifier=BUNDLE + ".mac"))
        else:
            write_plist(path / "Info.plist", dict(properties, CFBundleIdentifier=BUNDLE))
            for name in ("keyboard", "activity"):
                write_plist(path / "PlugIns" / f"{name}.appex" / "Info.plist",
                            dict(properties, CFBundleIdentifier=f"{BUNDLE}.{name}"))
        return properties

    def test_app_binary_resources_and_plist(self):
        app = self.temp / "Fixture.app"
        props = self.make_app(app)
        binary = app / "Contents/MacOS/Fixture"
        binary.parent.mkdir()
        binary.write_bytes(b"\x00public asset\x00")
        self.gate("--app", app)
        binary.write_bytes(b"\x00HUSH_" + b"DIRECT\x00")
        self.gate("--app", app, rule="direct-flag", scope="app")
        binary.write_bytes(b"\x00_$s8HushType8Sim" + b"InputV\x00")
        self.gate("--app", app, rule="test-stub", scope="app")
        binary.unlink()
        info = app / "Contents/Info.plist"
        write_plist(info, dict(props, CFBundleIdentifier=BUNDLE + ".mac",
                               NSAppTransportSecurity={"NSAllowsArbitraryLoads": True}))
        self.gate("--app", app, rule="ats-exception", scope="app")
        write_plist(info, dict(props, CFBundleIdentifier=BUNDLE + ".mac", CFBundleShortVersionString="1.0.0"))
        self.gate("--app", app, rule="bundle-version", scope="app")

    def test_ios_archive_checks_embedded_targets_and_archive_info(self):
        archive = self.temp / "Fixture.xcarchive"
        app = archive / "Products/Applications/Fixture.app"
        props = self.make_app(app, mac=False)
        archive_info = dict(props, CFBundleIdentifier=BUNDLE, ApplicationPath="Applications/Fixture.app")
        write_plist(archive / "Info.plist", {"ApplicationProperties": archive_info})
        self.gate("--archive", archive)
        write_plist(archive / "Info.plist", {"ApplicationProperties": dict(archive_info, CFBundleVersion="4")})
        self.gate("--archive", archive, rule="archive-metadata", scope="archive")
        write_plist(archive / "Info.plist", {"ApplicationProperties": archive_info})
        for name in ("keyboard", "activity"):
            info = app / "PlugIns" / f"{name}.appex" / "Info.plist"
            write_plist(info, dict(props, CFBundleIdentifier=f"{BUNDLE}.{name}", CFBundleVersion="9"))
            self.gate("--archive", archive, rule="bundle-build", scope="archive")
            write_plist(info, dict(props, CFBundleIdentifier=f"{BUNDLE}.{name}"))
        shutil.rmtree(app / "PlugIns/keyboard.appex")
        self.gate("--archive", archive, rule="missing-ios-extensions", scope="archive")

    def test_dmg_inspects_payload(self):
        image = self.temp / "image"
        app = image / "Fixture.app"
        self.make_app(app)
        (image / "Applications").symlink_to("/Applications")
        mounted = None

        def mock_mount(command, **_kwargs):
            nonlocal mounted
            if command[1] == "attach":
                return subprocess.CompletedProcess(
                    command, 0, stdout=plistlib.dumps({"system-entities": [
                        {"dev-entry": "/dev/disk42", "potentially-mountable": True},
                    ]}),
                )
            if command[1] == "mount":
                mounted = Path(command[-2])
                shutil.copytree(image, mounted, dirs_exist_ok=True, symlinks=True)
            else:
                shutil.rmtree(mounted / "Fixture.app")
                (mounted / "Applications").unlink()
            return subprocess.CompletedProcess(command, 0)

        for leak in (False, True):
            dmg = self.temp / ("Fixture-leak.dmg" if leak else "Fixture.dmg")
            if leak:
                (app / "Contents/public.cer").touch()
            if shutil.which("hdiutil"):
                subprocess.run(["hdiutil", "create", "-quiet", "-fs", "HFS+", "-format", "UDZO",
                                "-srcfolder", str(image), str(dmg)], check=True, capture_output=True)
                self.gate("--dmg", dmg, rule="certificate-or-secret-path" if leak else None, scope="dmg")
            else:
                dmg.touch()
                check = check_release.ReleaseCheck()
                with patch.object(check_release.subprocess, "run", side_effect=mock_mount):
                    check.artifact(dmg, "dmg", (VERSION, "2", BUNDLE))
                self.assertEqual([issue["rule"] for issue in check.issues],
                                 ["certificate-or-secret-path"] if leak else [])

    def test_dmg_detaches_on_failed_attach_reply_or_volume_handling(self):
        main = {"dev-entry": "/dev/disk42", "content-hint": "GUID_partition_scheme"}
        volume = {"dev-entry": "/dev/disk43s1", "potentially-mountable": True}
        cases = [
            ([main, 123], 0, 0, "cannot-inspect-dmg"),
            ([main, {"potentially-mountable": True}], 0, 0, "cannot-inspect-dmg"),
            ([main], 0, 0, "unexpected-dmg-volumes"),
            ([main, volume, dict(volume, **{"dev-entry": "/dev/disk43s2"})], 0, 0, "unexpected-dmg-volumes"),
            ([main, volume], 1, 0, "cannot-inspect-dmg"),
            ([main, volume], 0, 1, "cannot-inspect-dmg"),
            (b'<plist><dict><key>dev-entry</key><string>/dev/disk42</string>', 0, 0, "cannot-inspect-dmg"),
        ]
        for entities, attach_status, mount_status, rule in cases:
            with self.subTest(entities=entities, attach_status=attach_status, mount_status=mount_status):
                mount = self.temp / "mount"
                mount.mkdir()
                payload = plistlib.dumps({"system-entities": entities}) if isinstance(entities, list) else entities

                def disk_command(command, **_kwargs):
                    status = {"attach": attach_status, "mount": mount_status, "detach": 0}[command[1]]
                    result = subprocess.CompletedProcess(command, status, stdout=payload if command[1] == "attach" else b"")
                    if _kwargs.get("check"):
                        result.check_returncode()
                    return result

                check = check_release.ReleaseCheck()
                with patch.object(check_release.tempfile, "mkdtemp", return_value=str(mount)), \
                     patch.object(check_release.subprocess, "run", side_effect=disk_command) as run:
                    check.disk_image(self.temp / "fixture.dmg", (VERSION, "2", BUNDLE))
                self.assertEqual(check.issues, [{"scope": "dmg", "path": ".", "rule": rule}])
                self.assertEqual(run.call_args.args[0], ["hdiutil", "detach", "/dev/disk42"])
                self.assertFalse(mount.exists())


class ManifestTests(ReleaseToolsTest):
    def test_manifest_from_real_bytes_and_tamper_detection(self):
        manifest, dmg = self.create_manifest()
        data = json.loads(manifest.read_text(encoding="utf-8"))
        expected = hashlib.sha256(dmg.read_bytes()).hexdigest()
        self.assertEqual((data["mac"]["bytes"], data["mac"]["sizeMB"], data["mac"]["sha256"]),
                         (1_500_000, 2, expected))
        self.assertIn(expected, (self.temp / "STATUS.md").read_text(encoding="utf-8"))
        self.cli("release", "verify-manifest", "--manifest", manifest, "--dmg", dmg)
        with dmg.open("r+b") as stream:
            stream.write(b"changed")
        self.assertIn("SHA-256", self.cli("release", "verify-manifest", "--manifest", manifest,
                                        "--dmg", dmg, ok=False).stderr)

    def test_invalid_manifest_fields(self):
        manifest, dmg = self.create_manifest()
        data = json.loads(manifest.read_text(encoding="utf-8"))
        for key, value in (("tag", "v9.9.9"), ("releaseDate", "2026-02-30"), ("releaseUrl", "https://example.org")):
            with self.subTest(key=key):
                manifest.write_text(json.dumps(dict(data, **{key: value})), encoding="utf-8")
                self.cli("release", "verify-manifest", "--manifest", manifest, "--dmg", dmg, ok=False)
        for key, value in (("sha256", "short"), ("sizeMB", True), ("bytes", -1), ("downloadUrl", "")):
            with self.subTest(key=key):
                bad = dict(data, mac=dict(data["mac"], **{key: value}))
                manifest.write_text(json.dumps(bad), encoding="utf-8")
                self.cli("release", "verify-manifest", "--manifest", manifest, "--dmg", dmg, ok=False)

    def test_notary_and_testflight_validation(self):
        self.create_manifest(receipt={"status": "Invalid"}, allow=False, ok=False)
        for value in (None, "", "  ", 42):
            with self.subTest(submission_id=value):
                result = self.create_manifest(receipt={"status": "Accepted", "id": value}, ok=False)
                self.assertIn("nonempty submission id", result.stderr)
        manifest, dmg = self.create_manifest(receipt={"status": "Invalid"})
        self.assertFalse(release.read_manifest(manifest)["mac"]["notarized"])
        self.cli("release", "publish-plan", "--manifest", manifest, "--dmg", dmg, ok=False)
        for url in (None, "http://testflight.apple.com/join/Example1", "https://testflight.apple.com.example.org/join/a",
                    "https://testflight.apple.com@other.example.org/join/a", "https://testflight.apple.com/join/a?x=y"):
            self.create_manifest(status="testflight", link=url, ok=False)
        self.create_manifest(link=TESTFLIGHT, ok=False)
        manifest, dmg = self.create_manifest(status="testflight", link=TESTFLIGHT)
        self.cli("release", "verify-manifest", "--manifest", manifest, "--dmg", dmg)

    def test_unsigned_dmg_rejects_forged_receipt_and_manifest(self):
        version = "99.0.3"
        dmg = self.temp / f"HushType-{version}.dmg"
        image = self.temp / "image"
        image.mkdir()
        (image / "fixture.txt").write_text("unsigned fixture", encoding="utf-8")
        subprocess.run(["hdiutil", "create", "-quiet", "-fs", "HFS+", "-format", "UDZO",
                        "-srcfolder", str(image), str(dmg)], check=True, capture_output=True)
        for allow in (False, True):
            result = self.create_manifest(version=version, receipt={"status": "Accepted", "id": "fake"},
                                          allow=allow, dmg=dmg, ok=False)
            self.assertIn("DMG notarization verification failed (codesign)", result.stderr)
            self.assertFalse((self.temp / f"manifest-{version}.json").exists())
        manifest, _ = self.create_manifest(version=version, dmg=dmg)
        data = release.read_manifest(manifest)
        data["mac"]["notarized"] = True
        manifest.write_text(json.dumps(data), encoding="utf-8")
        result = self.cli("release", "publish-plan", "--manifest", manifest, "--dmg", dmg, ok=False)
        self.assertIn("DMG notarization verification failed (codesign)", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_dmg_notarization_checks_signature_ticket_and_gatekeeper(self):
        dmg = self.temp / f"HushType-{VERSION}.dmg"
        path = str(dmg.resolve())
        expected = [
            ["codesign", "--verify", "--deep", "--strict", path],
            ["xcrun", "stapler", "validate", path],
            ["spctl", "--assess", "--type", "open", "--context", "context:primary-signature", path],
        ]

        def check_command(command, **kwargs):
            self.assertEqual(kwargs, {"check": True, "capture_output": True})

        with patch.object(release.subprocess, "run", side_effect=check_command) as run:
            release.verify_notarized_dmg(dmg)
            self.assertEqual([call.args[0] for call in run.call_args_list], expected)
        for index in (1, 2):
            with patch.object(release.subprocess, "run", side_effect=[
                    *(None for _ in range(index)), subprocess.CalledProcessError(1, expected[index]),
            ]) as run, self.assertRaisesRegex(ValueError, expected[index][0]):
                release.verify_notarized_dmg(dmg)
            self.assertEqual([call.args[0] for call in run.call_args_list], expected[:index + 1])

    def test_publish_plan_leaves_tags_unchanged_and_protects_existing_release(self):
        before = subprocess.check_output(["git", "tag", "--list"], cwd=ROOT)
        old, old_dmg = self.create_manifest(version="1.0.0")
        fresh, dmg = self.create_manifest(version="99.0.1")
        data = release.read_manifest(fresh)
        data["mac"]["notarized"] = True
        with patch.object(release, "verify_notarized_dmg") as verify, redirect_stdout(StringIO()) as output:
            with self.assertRaisesRegex(ValueError, "v1.0.0 is protected"):
                release.publish_plan(release.read_manifest(old), old_dmg)
            verify.assert_not_called()
            release.publish_plan(data, dmg)
            verify.assert_called_once_with(dmg)
        for fragment in ("gh release create", "--draft --verify-tag", "gh release download", "shasum -a 256 -c -"):
            self.assertIn(fragment, output.getvalue())
        self.assertEqual(subprocess.check_output(["git", "tag", "--list"], cwd=ROOT), before)

    def test_publish_plan_blocks_any_existing_tag_without_git_write(self):
        manifest, dmg = self.create_manifest(version="99.0.2")
        existing = subprocess.CompletedProcess(["git", "tag"], 0, stdout="v99.0.2\n")
        with patch.object(release.subprocess, "run", return_value=existing) as git, \
             patch.object(release, "verify_notarized_dmg") as verify:
            with self.assertRaisesRegex(ValueError, "tag already exists"):
                release.publish_plan(release.read_manifest(manifest), dmg)
            self.assertEqual(git.call_args.args[0], ["git", "tag", "--list", "v99.0.2"])
            verify.assert_not_called()


class SiteTests(ReleaseToolsTest):
    def fixture_site(self, site):
        site.mkdir()
        for name in ("CNAME", "site.css", "site.js", "film.mp4"):
            (site / name).write_text(update_site.SITE_NAME + "\n", encoding="utf-8")
        release_url, download, _ = release.urls(REPO, "1.0.0")
        (site / "index.html").write_text(f"""<!doctype html><html><body>
<a class="primary" href="{download}" download>下载 Mac 版 <svg></svg></a>
<a href="{release_url}">v1.0.0 更新记录</a>
<p>Mac 版已可下载，iPhone 版正在准备公开测试。</p>
<p>Apple 芯片 · macOS 14 及以上。安装包约 42 MB，已通过 Apple 公证。</p>
<a class="text-action" href="{download}">下载 Mac 版 1.0.0 <svg></svg></a>
<p>iOS 18 及以上。TestFlight 尚未开放，首个测试版本需通过 Apple 审核。</p>
<ol><li>开放后通过 TestFlight 安装，在主 App 核对服务域名并登录。</li></ol>
<p>Mac 版可以直接安装，iPhone 版的 TestFlight 邀请尚未开放。</p>
<video src="film.mp4"></video></body></html>
""", encoding="utf-8")
        (site / "privacy.html").write_text("<html><body><p>适用于轻声 1.0.0 的 Mac 下载版和 iPhone 公开版。"
                                           "更新于 2026 年 12 月 15 日。</p></body></html>\n", encoding="utf-8")

    @staticmethod
    def snapshot(site):
        return {path.relative_to(site): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in site.rglob("*") if path.is_file() and ".git" not in path.relative_to(site).parts}

    def test_site_upgrade_noop_rollback_and_testflight(self):
        original = os.environ.get("HUSH_SITE_SOURCE")
        site = self.temp / "site"
        if original:
            original = Path(original)
            before = self.snapshot(original)
            shutil.copytree(original, site, ignore=shutil.ignore_patterns(".git"))
        else:
            self.fixture_site(site)
        initial = self.snapshot(site)
        old, _ = self.create_manifest(version="1.0.0", date="2026-12-15", size=42_000_000)
        # The historical site already describes a notarized DMG.
        old_data = release.read_manifest(old)
        old_data["mac"]["notarized"] = True
        old.write_text(json.dumps(old_data), encoding="utf-8")
        fresh, _ = self.create_manifest()
        args = ["--site-dir", site, "--manifest"]
        local_args = ["--allow-unnotarized", *args]
        self.cli("update_site", *args, old, "--check")
        self.cli("update_site", *local_args, fresh, "--check", ok=False)
        self.cli("update_site", *local_args, fresh)
        updated = self.snapshot(site)
        self.assertEqual(initial.keys(), updated.keys())
        self.assertEqual({path.name for path in initial if initial[path] != updated[path]},
                         {"index.html", "privacy.html"})
        index = (site / "index.html").read_text(encoding="utf-8")
        self.assertNotIn("/v1.0.0", index)
        self.assertEqual(index.count(release.read_manifest(fresh)["mac"]["downloadUrl"]), 2)
        self.assertIn("安装包约 2 MB", index)
        self.assertNotIn("已通过 Apple 公证", index)
        self.assertIn("TestFlight 尚未开放", index)
        self.assertIn("更新于 2026 年 12 月 16 日", (site / "privacy.html").read_text(encoding="utf-8"))
        self.cli("update_site", *local_args, fresh, "--check")
        self.cli("update_site", *local_args, fresh)
        self.assertEqual(self.snapshot(site), updated)
        self.cli("update_site", *args, old)
        self.cli("update_site", *args, old, "--check")
        self.assertEqual(self.snapshot(site), initial)
        testflight, _ = self.create_manifest(status="testflight", link=TESTFLIGHT)
        self.cli("update_site", *local_args, testflight)
        self.cli("update_site", *local_args, testflight, "--check")
        index = (site / "index.html").read_text(encoding="utf-8")
        self.assertIn(f'href="{TESTFLIGHT}"', index)
        self.assertNotIn("尚未开放", index)
        self.cli("update_site", *args, old)
        self.assertEqual(self.snapshot(site), initial)
        if original:
            self.assertEqual(self.snapshot(original), before)

    def test_site_requires_notarized_manifest_for_update_and_check(self):
        site = self.temp / "site"
        self.fixture_site(site)
        manifest, _ = self.create_manifest()
        args = ["--site-dir", site, "--manifest", manifest]
        before = self.snapshot(site)
        result = self.cli("update_site", *args, ok=False)
        self.assertIn("require a notarized Mac release", result.stderr)
        self.assertEqual(self.snapshot(site), before)
        self.cli("update_site", *args, "--allow-unnotarized")
        updated = self.snapshot(site)
        result = self.cli("update_site", *args, "--check", ok=False)
        self.assertIn("require a notarized Mac release", result.stderr)
        self.assertEqual(self.snapshot(site), updated)
        self.cli("update_site", *args, "--allow-unnotarized", "--check")

    def test_site_rejects_wrong_cname_stale_links_and_broken_html_before_writing(self):
        site = self.temp / "site"
        self.fixture_site(site)
        manifest, _ = self.create_manifest()
        args = ["--site-dir", site, "--manifest", manifest, "--allow-unnotarized"]
        path = site / "index.html"
        content = path.read_text(encoding="utf-8")
        for broken in (content.replace("</video>", ""), content.replace("</body>",
                       '<a href="HushType-1.0.0.dmg">stale</a></body>')):
            path.write_text(broken, encoding="utf-8")
            before = self.snapshot(site)
            self.cli("update_site", *args, ok=False)
            self.assertEqual(self.snapshot(site), before)
        path.write_text(content, encoding="utf-8")
        (site / "CNAME").write_text("example.org", encoding="utf-8")
        before = self.snapshot(site)
        self.cli("update_site", *args, ok=False)
        self.assertEqual(self.snapshot(site), before)

    def test_site_recovers_on_second_file_replace_failure(self):
        site = self.temp / "site"
        self.fixture_site(site)
        files = [site / "index.html", site / "privacy.html"]
        before = self.snapshot(site)
        atomic_replace = os.replace

        def fail_once(src, dst):
            if src.name == "privacy.html.new":
                raise OSError("fixture write failure")
            atomic_replace(src, dst)

        with patch.object(update_site.os, "replace", side_effect=fail_once), self.assertRaises(OSError):
            update_site.write_updates(site, {file: (file.read_bytes(), b"new") for file in files})
        self.assertEqual(self.snapshot(site), before)
