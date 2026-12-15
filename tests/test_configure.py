from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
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
        with patch.object(configure, "ROOT", self.root), patch("sys.argv", argv), \
             redirect_stderr(StringIO()), redirect_stdout(StringIO()):
            configure.main()
        return (self.root/"project.local.yml").read_text()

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
        (self.root/"Resources").mkdir()
        (self.root/"Resources/public.cer").touch()
        with self.assertRaises(SystemExit):
            self.build("--public-release")

    def test_unsafe_or_mixed_settings_never_build(self):
        for host in ["", "https://voice.example.org", "voice.example.org/path", "localhost",
                     "192.168.1.1", "voice.example.invalid", "voice.example.org:8080", "voice.example.org\nbad"]:
            with self.assertRaises(SystemExit):
                self.build("--enterprise-host", host)
        with self.assertRaises(SystemExit):
            self.build("--enterprise-host", "voice.example.org", "--host", "private.example.org")
        (self.root/"Resources").mkdir()
        (self.root/"Resources/public.cer").touch()
        with self.assertRaises(SystemExit):
            self.build("--enterprise-host", "voice.example.org")
        self.assertFalse((self.root/"project.local.yml").exists())
