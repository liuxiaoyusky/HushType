from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts import configure


class EnterpriseBuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root/"project.yml").write_text((configure.ROOT/"project.yml").read_text())

    def build(self, *args):
        argv = ["configure", "--team", "123456789A", "--bundle-id", "org.example.hushtype.testcorp", *args]
        self.stderr = StringIO()
        with patch.object(configure, "ROOT", self.root), patch("sys.argv", argv), \
             redirect_stderr(self.stderr), redirect_stdout(StringIO()):
            configure.main()
        output = Path(args[args.index("--output") + 1]) if "--output" in args else self.root/"project.local.yml"
        return output.read_text()

    def fixture_certificate(self):
        (self.root/"Resources").mkdir()
        (self.root/"Resources/public.cer").touch()

    def test_managed_host_replaces_personal_exceptions(self):
        spec = self.build("--enterprise-host", "voice.example.org")
        self.assertEqual(spec.count('HushEnterpriseHost: "voice.example.org"'), 2)
        self.assertNotIn("HushHost:", spec)
        self.assertNotIn("NSAppTransportSecurity", spec)
        self.assertNotIn("HushEnterpriseHost", spec.split("  HushKeyboard:\n", 1)[1])
        self.assertNotIn("HushEnterpriseHost", self.build())

    def test_public_release_excludes_private_transport(self):
        spec = self.build("--public-release")
        for marker in ("HushHost", "dictation.example.invalid", "NSExceptionDomains", "HushEnterpriseHost"):
            self.assertNotIn(marker, spec)
        self.assertIn("org.example.hushtype.testcorp.bridge", spec)
        self.fixture_certificate()
        with self.assertRaises(SystemExit):
            self.build("--public-release")

    def test_unsafe_or_mixed_settings_never_build(self):
        for host in ["", "https://voice.example.org", "voice.example.org/path", "localhost",
                     ".".join(("192", "168", "1", "1")), "voice.example.invalid",
                     "voice.example.org:8080", "voice.example.org\nbad"]:
            with self.assertRaises(SystemExit):
                self.build("--enterprise-host", host)
        with self.assertRaises(SystemExit):
            self.build("--enterprise-host", "voice.example.org", "--host", "private.example.org")
        self.fixture_certificate()
        with self.assertRaises(SystemExit):
            self.build("--enterprise-host", "voice.example.org")
        self.assertFalse((self.root/"project.local.yml").exists())

    def test_source_defaults_keep_inherited_versions_and_placeholder(self):
        spec = self.build()
        for text in ("MARKETING_VERSION: 1.0.0", "CURRENT_PROJECT_VERSION: 1",
                     'DEVELOPMENT_TEAM: "123456789A"', configure.HOST):
            self.assertIn(text, spec)
        self.assertEqual(spec.count("CFBundleVersion: $(CURRENT_PROJECT_VERSION)"), 4)

    def test_personal_bridge_keeps_pairing_off_keyboard(self):
        with self.assertRaises(SystemExit):
            self.build("--host", "pairing.example.org")
        self.fixture_certificate()
        spec = self.build("--host", "pairing.example.org")
        self.assertEqual(spec.count("HushHost: pairing.example.org"), 2)
        self.assertNotIn(configure.HOST, spec)
        self.assertNotIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS", spec)
        self.assertNotIn("HushHost", spec.split("  HushKeyboard:\n", 1)[1])

    def test_personal_direct_adds_keyboard_transport_and_compilation_flags(self):
        self.fixture_certificate()
        spec = self.build("--host", "alternative.example.org", "--enable-direct")
        phone, keyboard = spec.split("  HushKeyboard:\n", 1)
        keyboard, activity = keyboard.split("  HushActivity:\n", 1)
        direct = "HUSH_" + "DIRECT"
        keyboard_flag = "HUSH_" + "KEYBOARD"
        self.assertIn(direct, phone.split("  HushPhone:\n", 1)[1])
        self.assertNotIn(direct, phone.split("  HushPhone:\n", 1)[0])
        self.assertIn(f"$(inherited) {direct} {keyboard_flag}", keyboard)
        self.assertNotIn(direct, activity)
        self.assertIn("NSMicrophoneUsageDescription:", keyboard)
        self.assertIn("NSExceptionDomains:\n            alternative.example.org:", keyboard)
        self.assertEqual(spec.count("HushHost: alternative.example.org"), 3)

    def test_version_build_and_output(self):
        output = self.root / "test spec.yml"
        spec = self.build("--public-release", "--version", "1.1.0", "--build", "42", "--output", str(output))
        self.assertIn("MARKETING_VERSION: 1.1.0", spec)
        self.assertIn("CURRENT_PROJECT_VERSION: 42", spec)
        self.assertEqual(spec.count("CFBundleVersion: $(CURRENT_PROJECT_VERSION)"), 4)
        self.assertFalse((self.root/"project.local.yml").exists())
        self.assertEqual((self.root/"project.yml").read_bytes(), (configure.ROOT/"project.yml").read_bytes())

    def test_invalid_build_version_and_direct_modes(self):
        for args in (("--enable-direct",), ("--public-release", "--enable-direct"),
                     ("--enterprise-host", "voice.example.org", "--enable-direct"),
                     ("--version", "1.1"), ("--version", "1.01.0"), ("--version", "1.1.0-beta"),
                     ("--build", "0"), ("--build", "-1"), ("--build", "1.5"),
                     ("--output", str(self.root/"project.yml"))):
            with self.subTest(args=args), self.assertRaises(SystemExit):
                self.build(*args)
        self.assertFalse((self.root/"project.local.yml").exists())

    def test_empty_personal_host_is_rejected(self):
        with self.assertRaises(SystemExit):
            self.build("--host", "")
        self.assertIn("hostname", self.stderr.getvalue())
        self.assertFalse((self.root / "project.local.yml").exists())

    def test_template_placeholder_counts_are_checked(self):
        template = self.root / "project.yml"
        source = template.read_text()
        team = '    DEVELOPMENT_TEAM: ""'
        for spec, marker in (
            (source.replace(team, '    DEVELOPMENT_TEAM: "123456789A"'), "DEVELOPMENT_TEAM"),
            (source.replace(team, f"{team}\n{team}"), "DEVELOPMENT_TEAM"),
            (source.replace(configure.BUNDLE, "org.example.other", 1), "bundle identifier"),
            (source + f"# {configure.BUNDLE}\n", "bundle identifier"),
        ):
            with self.subTest(marker=marker), self.assertRaises(SystemExit):
                template.write_text(spec)
                self.build()
            self.assertIn(marker, self.stderr.getvalue())
        self.assertFalse((self.root / "project.local.yml").exists())

    def test_output_cannot_overwrite_tracked_file_or_symlink(self):
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        tracked = self.root / "tracked[spec].yml"
        tracked.write_bytes(b"tracked fixture\n")
        subprocess.run(["git", "--literal-pathspecs", "add", "--", tracked.name], cwd=self.root, check=True)
        link = self.root / "linked.yml"
        link.symlink_to(tracked)
        for output, error in ((tracked, "tracked repository file"),
                              (tracked.with_name(tracked.name.upper()), "tracked repository file"),
                              (link, "symbolic link")):
            with self.subTest(output=output), self.assertRaises(SystemExit):
                self.build("--output", str(output))
            self.assertIn(error, self.stderr.getvalue())
            self.assertEqual(tracked.read_bytes(), b"tracked fixture\n")

    def test_missing_or_unwritable_output_reports_argument_error(self):
        missing = self.root / "missing" / "spec.yml"
        with self.assertRaises(SystemExit) as error:
            self.build("--output", str(missing))
        self.assertEqual(error.exception.code, 2)
        self.assertIn("cannot write output spec", self.stderr.getvalue())
        with patch.object(Path, "write_text", side_effect=PermissionError("fixture permission denied")), \
             self.assertRaises(SystemExit) as error:
            self.build()
        self.assertEqual(error.exception.code, 2)
        self.assertIn("fixture permission denied", self.stderr.getvalue())
        self.assertNotIn("Traceback", self.stderr.getvalue())
