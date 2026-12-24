"""The app's version and its release notes move together: a forgotten bump would publish nothing."""
import json
import re
import unittest
from pathlib import Path

IOS = Path(__file__).resolve().parents[1]


class ReleaseVersion(unittest.TestCase):
    def test_the_notes_name_the_version_being_built(self):
        version = re.search(r"MARKETING_VERSION: '([^']+)'", (IOS / 'project.yml').read_text(encoding='utf-8'))
        title = json.loads((IOS / 'release-notes.json').read_text(encoding='utf-8'))['title']
        self.assertIsNotNone(version)
        self.assertTrue(title.endswith('· ' + version.group(1)), f'{title!r} is not for {version.group(1)}')


if __name__ == '__main__':
    unittest.main()
