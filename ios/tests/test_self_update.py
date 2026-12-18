import hashlib
import io
import json
import plistlib
import sys
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))

import native_test_server  # noqa: E402
from publish import feed_version  # noqa: E402


class FeedVersionTests(unittest.TestCase):
    def test_entry_carries_the_checksum_and_the_notes(self):
        manifest = {'version': '0.6.3', 'sha256': 'ab' * 32, 'minimumOSVersion': '26.0'}
        release = {'published_at': '2026-12-18T10:00:00Z'}
        asset = {'browser_download_url': 'https://github.com/x/releases/download/native-ios-v0.6.3/Lumen.ipa', 'size': 7500000}
        notes = {'description': 'Updates inside Lumen.', 'notes': ['First.', 'Second.']}
        entry = feed_version(manifest, release, asset, notes)
        self.assertEqual(entry['sha256'], 'ab' * 32)
        self.assertEqual(entry['date'], '2026-12-18')
        self.assertEqual(entry['size'], 7500000)
        self.assertEqual(entry['localizedDescription'], 'Updates inside Lumen.\n\n• First.\n• Second.')
        self.assertEqual(feed_version(manifest, release, asset, {'description': 'Only this.'})['localizedDescription'], 'Only this.')

    def test_current_release_notes_have_what_publish_needs(self):
        notes = json.loads((Path(__file__).resolve().parents[1] / 'release-notes.json').read_text(encoding='utf-8'))
        self.assertTrue(notes['title'] and notes['description'])
        self.assertTrue(all(isinstance(note, str) and note for note in notes['notes']))


class UpdateFixtureTests(unittest.TestCase):
    def test_fixture_feed_matches_the_ipa_it_serves(self):
        feed = native_test_server.update_feed()
        newest = feed['apps'][0]['versions'][0]
        self.assertEqual(newest['version'], native_test_server.UPDATE_VERSION)
        self.assertEqual(newest['size'], len(native_test_server.UPDATE_IPA))
        self.assertEqual(newest['sha256'], hashlib.sha256(native_test_server.UPDATE_IPA).hexdigest())
        self.assertTrue(newest['downloadURL'].startswith('http://127.0.0.1:18081/v1/lumen-update/'))

    def test_fixture_ipa_is_a_lumen_app_at_the_update_version(self):
        with zipfile.ZipFile(io.BytesIO(native_test_server.UPDATE_IPA)) as archive:
            info = plistlib.loads(archive.read('Payload/Lumen.app/Info.plist'))
            executable = archive.getinfo('Payload/Lumen.app/Lumen')
        self.assertEqual(info['CFBundleIdentifier'], 'io.github.seifonyx.lumen')
        self.assertEqual(info['CFBundleShortVersionString'], native_test_server.UPDATE_VERSION)
        self.assertEqual(info['CFBundleExecutable'], 'Lumen')
        self.assertEqual((executable.external_attr >> 16) & 0o777, 0o755)


if __name__ == '__main__':
    unittest.main()
