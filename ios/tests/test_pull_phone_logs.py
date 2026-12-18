import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import pull_phone_logs  # noqa: E402


class SummaryTests(unittest.TestCase):
    def test_summary_reports_freezes_stutters_models_and_errors(self):
        lines = [
            {'t': '2026-12-18T10:00:00Z', 's': 'a1', 'a': 'app', 'e': 'launch', 'l': 'i', 'version': '0.7.1'},
            {'t': '2026-12-18T10:00:01Z', 's': 'a1', 'a': 'hang', 'e': 'main_thread', 'l': 'w', 'ms': 820, 'screen': 'chat', 'crumbs': ['sync.chats_changed']},
            {'t': '2026-12-18T10:00:02Z', 's': 'a1', 'a': 'frame', 'e': 'stutter', 'l': 'i', 'lostMs': 300, 'worstMs': 120, 'screen': 'models'},
            {'t': '2026-12-18T10:00:03Z', 's': 'a1', 'a': 'reply', 'e': 'first_word', 'l': 'i', 'model': 'groq:llama', 'ms': 400},
            {'t': '2026-12-18T10:00:04Z', 's': 'a1', 'a': 'reply', 'e': 'attempt_failed', 'l': 'w', 'model': 'gemini:flash', 'error': 'http429'},
            {'t': '2026-12-18T10:00:05Z', 's': 'a1', 'a': 'sync', 'e': 'account_keys_failed', 'l': 'e', 'error': 'url-1009'},
        ]
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / 'lumen-2026-12-18.jsonl').write_text('\n'.join(json.dumps(line) for line in lines) + '\nnot json\n', encoding='utf-8')
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                pull_phone_logs.summarize(Path(folder))
        text = out.getvalue()
        self.assertIn('Freezes (main thread stuck 250 ms or more): 1', text)
        self.assertIn('820 ms on chat', text)
        self.assertIn('models: 300 ms', text)
        self.assertIn('groq:llama: 400 (1)', text)
        self.assertIn('gemini:flash http429: 1', text)
        self.assertIn('account_keys_failed', text)


if __name__ == '__main__':
    unittest.main()
