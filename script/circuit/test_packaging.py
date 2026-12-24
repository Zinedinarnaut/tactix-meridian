"""Check the isolated browser's packaging and keep test hooks out of regular apps."""
from contextlib import contextmanager
import importlib.util
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest
from unittest.mock import patch

from network import ROOT

spec = importlib.util.spec_from_file_location("isolated_build", ROOT / "script/isolated/build.py")
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class PackagingTests(unittest.TestCase):
    @contextmanager
    def benchmark_bundle(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(build, "run"), \
                patch.object(build, "output", return_value=""):
            app = Path(directory) / "Fixture.app"
            contents = app / "Contents"
            host = contents / "XPCServices/AtlasHost.xpc/Contents"
            for bundle, executable in [(contents, "Atlas"), (host, "AtlasHost")]:
                (bundle / "MacOS").mkdir(parents=True)
                (bundle / "MacOS" / executable).touch()
            (host / "Frameworks" / build.FRAMEWORK).mkdir(parents=True)
            shutil.copytree(build.LISTS, host / "Resources/Shields")
            info = dict(CFBundleIdentifier=build.BENCHMARK_ID, CFBundleExecutable="Atlas",
                        CFBundleVersion="50", AtlasTestRun="fixture", AtlasBrowserProcess="XPC")
            (contents / "Info.plist").write_bytes(plistlib.dumps(info))
            (host / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleIdentifier=build.BENCHMARK_ID + ".host")))
            build.verify(app)
            yield app

    def test_benchmark_must_not_register_as_a_browser(self):
        manifest = plistlib.loads(build.MANIFEST.read_bytes())
        with self.benchmark_bundle() as app:
            plist = app / "Contents/Info.plist"
            info = plistlib.loads(plist.read_bytes())
            for key in ("CFBundleURLTypes", "CFBundleDocumentTypes"):
                with self.subTest(key=key):
                    plist.write_bytes(plistlib.dumps({**info, key: manifest[key]}))
                    with self.assertRaisesRegex(RuntimeError, "URL registrations"):
                        build.verify(app)

    def test_filter_lists_must_match_the_pinned_checksums(self):
        with self.benchmark_bundle() as app:
            filters = app / "Contents/XPCServices/AtlasHost.xpc/Contents/Resources/Shields"
            with (filters / "easyprivacy.txt").open("ab") as stream:
                stream.write(b"\n! modified\n")
            with self.assertRaisesRegex(ValueError, "pinned Meridian filter lists"):
                build.verify(app)

    def test_regular_browser_rejects_retired_helper(self):
        with self.benchmark_bundle() as app:
            helper = app / "Contents/Helpers/AtlasCircuit"
            helper.parent.mkdir()
            helper.touch(mode=0o755)
            with self.assertRaisesRegex(RuntimeError, "Retired local relay"):
                build.verify(app)
            helper.unlink()
            helper.symlink_to("missing")
            with self.assertRaisesRegex(RuntimeError, "Retired local relay"):
                build.verify(app)

    def test_circuit_excluded_from_ordinary_builds(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(build, "run") as run:
            work = Path(directory)
            with self.assertRaises(ValueError):
                build.compile_host(work, "daily", circuit=True)
            with self.assertRaises(ValueError):
                build.compile_tests(work, True, circuit=True)
            for mode in ["daily", "benchmark", "full-test"]:
                with self.subTest(mode=mode), self.assertRaises(ValueError):
                    build.stage(work, work / "Test.app", mode, circuit_port=40000)
            run.assert_not_called()
            self.assertEqual(list(work.iterdir()), [])

    def test_only_integer_high_ports_in_probe(self):
        for port in [0, -1, 1023, 65536, 8443.0, True, "8443", None]:
            with self.subTest(port=port), self.assertRaises(ValueError):
                build.validate_circuit_port(port)
        for port in [1024, 65535]:
            build.validate_circuit_port(port)
