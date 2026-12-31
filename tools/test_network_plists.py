"""Offline tests for Release/Debug bundle separation, independent of Xcode."""
import plistlib
from pathlib import Path
import runpy
import tempfile
import unittest

policy = runpy.run_path(str(Path(__file__).with_name("network-plists.py")))


class NetworkPlists(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.app = self.root / "QuizGate.app"
        self.monitor = self.app / "PlugIns" / "QuizGateMonitor.appex"
        self.monitor.mkdir(parents=True)
        self.release = {"QUIZGATE_API_BASE": policy["RELEASE_ENDPOINT"]}
        for target in (self.app, self.monitor):
            (target / "Info.plist").write_bytes(plistlib.dumps(self.release, fmt=plistlib.FMT_BINARY))

    def test_release_requires_both_endpoints(self):
        policy["verify"](self.app)
        for invalid in ({}, {"QUIZGATE_API_BASE": "http://192.168.1.1"},
                        {"QUIZGATE_API_BASE": "https://localhost"},
                        {"QUIZGATE_API_BASE": "$(QUIZGATE_API_BASE)"},
                        {**self.release, "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True}}):
            for target in (self.app, self.monitor):
                with self.subTest(target=target, invalid=invalid):
                    path = target / "Info.plist"
                    path.write_bytes(plistlib.dumps(invalid))
                    with self.assertRaises(SystemExit):
                        policy["verify"](self.app)
                    path.write_bytes(plistlib.dumps(self.release))

    def test_debug_leaves_production_plists_intact(self):
        targets = [self.root / "App", self.root / "Extensions/Monitor"]
        for target in targets:
            target.mkdir(parents=True)
            (target / "Info.plist").write_bytes(plistlib.dumps(self.release))
        policy["debug"](self.root)
        for target in targets:
            path = self.root / "GeneratedConfig" / target.name / "Debug-Info.plist"
            debug = plistlib.loads(path.read_bytes())
            self.assertTrue(debug["NSAppTransportSecurity"]["NSAllowsArbitraryLoads"])
            self.assertEqual(plistlib.loads((target / "Info.plist").read_bytes()), self.release)


if __name__ == "__main__":
    unittest.main()
