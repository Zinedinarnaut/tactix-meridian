import hashlib
import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest import mock


spec = importlib.util.spec_from_file_location("cef_archive", Path(__file__).resolve().parents[1] / "cef_archive.py")
cef = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cef)


class CEFArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.cache = self.root / "cache"
        self.folder = "cef_binary_test_macosarm64_minimal"
        self.archive = self.root / "cef.tar.bz2"

    def write_archive(self, additions=(), include_required=True):
        with tarfile.open(self.archive, "w:bz2") as archive:
            if include_required:
                for name in cef.REQUIRED_FILES:
                    info = tarfile.TarInfo(self.folder + "/" + name)
                    info.size = 6
                    archive.addfile(info, io.BytesIO(b"engine"))
            for info, data in additions:
                archive.addfile(info, io.BytesIO(data) if data is not None else None)
        return hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def original_installation(self):
        target = self.cache / self.folder
        target.mkdir(parents=True)
        (target / "keep.txt").write_text("working installation")
        return target

    def assert_original_preserved(self, target):
        self.assertEqual((target / "keep.txt").read_text(), "working installation")
        self.assertFalse((target / cef.MARKER).exists())
        self.assertEqual(list(self.cache.glob(".cef-stage-*")), [])

    def test_staged_install_and_cache_reuse(self):
        digest = self.write_archive()
        target = self.original_installation()
        self.assertTrue(cef.install(self.archive, self.cache, self.folder, digest))
        self.assertFalse((target / "keep.txt").exists())
        self.assertEqual((target / cef.MARKER).read_text(), digest + "\n")
        self.assertTrue(cef.required_files_present(target))
        with mock.patch.object(cef.tarfile, "open", side_effect=AssertionError("cache should be reused")):
            self.assertFalse(cef.install(self.archive, self.cache, self.folder, digest))
        self.assertEqual(list(self.cache.glob(".cef-stage-*")), [])

    def test_bad_digest_does_not_touch_working_installation(self):
        self.write_archive()
        target = self.original_installation()
        with self.assertRaises(cef.ArchiveError):
            cef.install(self.archive, self.cache, self.folder, "0" * 64)
        self.assert_original_preserved(target)

    def test_cached_marker_does_not_bypass_archive_verification(self):
        digest = self.write_archive()
        cef.install(self.archive, self.cache, self.folder, digest)
        self.archive.write_bytes(b"changed network artifact")
        with self.assertRaises(cef.ArchiveError):
            cef.install(self.archive, self.cache, self.folder, digest)
        self.assertTrue(cef.required_files_present(self.cache / self.folder))

    def test_missing_required_file_reinstalls_incomplete_cache(self):
        digest = self.write_archive()
        cef.install(self.archive, self.cache, self.folder, digest)
        (self.cache / self.folder / cef.REQUIRED_FILES[0]).unlink()
        self.assertTrue(cef.install(self.archive, self.cache, self.folder, digest))
        self.assertTrue(cef.required_files_present(self.cache / self.folder))

    def test_traversal_and_unexpected_roots_are_rejected_before_writing(self):
        target = self.original_installation()
        for name in (self.folder + "/../../escape", "/" + self.folder + "/absolute",
                     "other-root/file", self.folder + "/a/../escape", self.folder + "/a\\escape"):
            with self.subTest(name=name):
                info = tarfile.TarInfo(name)
                info.size = 4
                digest = self.write_archive([(info, b"evil")])
                with self.assertRaises(cef.ArchiveError):
                    cef.install(self.archive, self.cache, self.folder, digest)
                self.assert_original_preserved(target)
                self.assertFalse((self.root / "escape").exists())

    def test_symlinks_hardlinks_and_devices_are_rejected(self):
        target = self.original_installation()
        for kind in (tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.CHRTYPE, tarfile.FIFOTYPE):
            with self.subTest(kind=kind):
                info = tarfile.TarInfo(self.folder + "/unsafe")
                info.type = kind
                info.linkname = "../../escape"
                digest = self.write_archive([(info, None)])
                with self.assertRaises(cef.ArchiveError):
                    cef.install(self.archive, self.cache, self.folder, digest)
                self.assert_original_preserved(target)

    def test_duplicate_files_are_rejected(self):
        target = self.original_installation()
        info = tarfile.TarInfo(self.folder + "/" + cef.REQUIRED_FILES[0])
        info.size = 4
        digest = self.write_archive([(info, b"evil")])
        with self.assertRaises(cef.ArchiveError):
            cef.install(self.archive, self.cache, self.folder, digest)
        self.assert_original_preserved(target)

    def test_extraction_size_and_member_count_limits(self):
        target = self.original_installation()
        digest = self.write_archive()
        for limit, value in (("MAXIMUM_EXPANDED_BYTES", 5), ("MAXIMUM_MEMBERS", 1)):
            with self.subTest(limit=limit), mock.patch.object(cef, limit, value):
                with self.assertRaises(cef.ArchiveError):
                    cef.install(self.archive, self.cache, self.folder, digest)
                self.assert_original_preserved(target)

    def test_incomplete_archive_does_not_replace_old_install(self):
        target = self.original_installation()
        digest = self.write_archive(include_required=False)
        with self.assertRaises(cef.ArchiveError):
            cef.install(self.archive, self.cache, self.folder, digest)
        self.assert_original_preserved(target)

    def test_invalid_tar_with_valid_digest_preserves_old_install(self):
        target = self.original_installation()
        self.archive.write_bytes(b"not an archive")
        digest = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        with self.assertRaises(tarfile.TarError):
            cef.install(self.archive, self.cache, self.folder, digest)
        self.assert_original_preserved(target)

    def test_symlink_archive_and_destination_are_rejected(self):
        digest = self.write_archive()
        link = self.root / "archive-link"
        link.symlink_to(self.archive)
        with self.assertRaises(OSError):
            with cef.verified_stream(link, digest):
                pass
        self.cache.mkdir()
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()
        (self.cache / self.folder).symlink_to(elsewhere, target_is_directory=True)
        with self.assertRaises(cef.ArchiveError):
            cef.install(self.archive, self.cache, self.folder, digest)
        self.assertEqual(list(elsewhere.iterdir()), [])

    def test_failed_promotion_restores_previous_directory(self):
        target = self.original_installation()
        digest = self.write_archive()
        original_rename = Path.rename

        def fail_prepared_promotion(source, destination):
            if source.name == self.folder and source.parent.name.startswith(".cef-stage-"):
                raise OSError("simulated promotion failure")
            return original_rename(source, destination)

        with mock.patch.object(Path, "rename", fail_prepared_promotion):
            with self.assertRaises(OSError):
                cef.install(self.archive, self.cache, self.folder, digest)
        self.assert_original_preserved(target)


if __name__ == "__main__":
    unittest.main()
