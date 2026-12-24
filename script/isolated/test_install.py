"""Exercise the upgrade transaction with generated files only, never a live browser."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import install


class UpgradeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.support = self.root / 'Library/Application Support'
        self.destination = self.root / 'copy'
        self.destination.mkdir()
        self.app = self.root / 'Atlas.app'
        self.staged = self.root / 'fresh/Atlas.app'
        for folder, value in [(self.app, 'old'), (self.staged, 'new')]:
            folder.mkdir(parents=True)
            (folder / 'marker').write_text(value)
        for folder in [self.support / 'NativeAtlas/Encrypted', self.support / 'NativeAtlas/Encrypted/Profiles/synthetic',
                       self.support / 'NativeChrome/Chromium/Default', self.support.parent / 'Preferences']:
            folder.mkdir(parents=True)
            name = 'com.ziz.native-atlas.plist' if folder.name == 'Preferences' else 'fixture'
            (folder / name).write_bytes(b'opaque fixture bytes')
        (self.support / 'NativeChrome/link').symlink_to('Chromium/Default/fixture')

    def test_backup_preserves_original_and_both_profiles(self):
        install.backup_profiles(self.support, self.destination)
        for folder in ['NativeAtlas', 'NativeChrome']:
            self.assertTrue(install.verify_copy(self.support / folder, self.destination / folder))
        self.assertTrue((self.destination / 'NativeChrome/link').is_symlink())
        self.assertTrue((self.destination / 'com.ziz.native-atlas.plist').exists())
        (self.destination / 'NativeAtlas/Encrypted/fixture').write_bytes(b'changed')
        self.assertFalse(install.verify_copy(self.support / 'NativeAtlas', self.destination / 'NativeAtlas'))

    def test_atomic_exchange_can_be_reversed(self):
        install.swap(self.staged, self.app)
        self.assertEqual((self.app / 'marker').read_text(), 'new')
        self.assertEqual((self.staged / 'marker').read_text(), 'old')
        install.swap(self.staged, self.app)
        self.assertEqual((self.app / 'marker').read_text(), 'old')

    def transaction(self, validation_error=None, reopened=False, destination=None):
        metadata = {'AtlasBrowserProcess': 'XPC'} if destination else {}
        with patch.multiple(install, APP=destination or self.app, CANDIDATE=self.staged, SUPPORT=self.support), \
             patch.object(install, 'verify_candidate'), patch.object(install, 'metadata', return_value=metadata), \
             patch.object(install, 'close_browser'), patch.object(install, 'running', side_effect=[{}, {123: 1} if reopened else {}, {}, {}]), \
             patch.object(install.build, 'verify', side_effect=validation_error):
            install.install()

    def test_rebrand_keeps_existing_xpc_profile_and_rollback(self):
        destination = self.root / 'TACTIX Meridian.app'
        self.transaction(destination=destination)
        self.assertFalse(self.app.exists())
        self.assertEqual((destination / 'marker').read_text(), 'new')
        previous = next((self.support / 'Atlas Upgrades').glob('*/Atlas.previous'))
        self.assertEqual((previous / 'marker').read_text(), 'old')
        for folder in ('NativeAtlas', 'NativeChrome'):
            self.assertTrue(install.verify_copy(self.support / folder, previous.parent / folder))

    def test_rebrand_rollback_restores_original_path(self):
        destination = self.root / 'TACTIX Meridian.app'
        with self.assertRaises(RuntimeError):
            self.transaction(validation_error=RuntimeError('invalid build'), destination=destination)
        self.assertFalse(destination.exists())
        self.assertEqual((self.app / 'marker').read_text(), 'old')
        self.assertEqual((self.staged / 'marker').read_text(), 'new')

    def test_rebrand_stops_when_both_apps_exist(self):
        destination = self.root / 'TACTIX Meridian.app'
        destination.mkdir()
        with self.assertRaises(SystemExit):
            self.transaction(destination=destination)
        self.assertEqual((self.app / 'marker').read_text(), 'old')
        self.assertEqual((self.staged / 'marker').read_text(), 'new')

    def test_install_retains_rollback_and_data(self):
        self.transaction()
        old = next((self.support / 'Atlas Upgrades').glob('*/Atlas.previous'))
        self.assertEqual((old / 'marker').read_text(), 'old')
        self.assertEqual((self.app / 'marker').read_text(), 'new')
        self.assertTrue(install.verify_copy(self.support / 'NativeAtlas', old.parent / 'NativeAtlas'))

    def test_failed_verification_reverses_install(self):
        with self.assertRaises(RuntimeError):
            self.transaction(RuntimeError('bad signature'))
        self.assertEqual((self.app / 'marker').read_text(), 'old')
        self.assertEqual((self.staged / 'marker').read_text(), 'new')

    def test_reopened_browser_stops_install(self):
        with self.assertRaises(SystemExit):
            self.transaction(reopened=True)
        self.assertEqual((self.app / 'marker').read_text(), 'old')

    def test_no_exchange_on_incomplete_profile_copy(self):
        with patch.object(install, 'verify_copy', return_value=False), self.assertRaises(SystemExit):
            self.transaction()
        self.assertEqual((self.app / 'marker').read_text(), 'old')


if __name__ == '__main__':
    unittest.main()
