import importlib.util
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("inspector", Path(__file__).parents[1] / "scripts/inspect-conversations.py")
inspector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inspector)


class InspectorTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = Path(self.directory.name) / "conversations.sqlite"
        self.writer = sqlite3.connect(self.path)
        self.writer.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE sessions (id TEXT PRIMARY KEY, title TEXT, updated_at REAL, revision INTEGER);
            CREATE TABLE messages (session_id TEXT, message_id TEXT, sort_order INTEGER, payload BLOB);
            INSERT INTO sessions VALUES ('ABC','截图复现',123,1);
        """)
        self.text = '```python\r\nprint("你好🙂")\r\n```\n$\\alpha$'
        self.writer.execute("INSERT INTO messages VALUES (?,?,?,?)", ("ABC", "m1", 0,
            json.dumps({"role": "assistant", "text": self.text, "reasoningText": "思考", "assistantVariants": [
                {"id": "v1", "text": "旧版", "reasoningText": "", "attachments": ["excluded"]}]}).encode()))
        self.writer.commit()

    def tearDown(self):
        self.writer.close()
        self.directory.cleanup()

    def test_list_reads_committed_wal_without_exposing_message_text(self):
        result = inspector.read_conversations(self.path)
        self.assertEqual(result["sessions"][0]["messages"], 1)
        self.assertNotIn("text", result["sessions"][0])

    def test_exact_raw_text_and_variant_filter(self):
        message = inspector.read_conversations(self.path, "abc")["messages"][0]
        self.assertEqual(message["text"], self.text)
        self.assertEqual(message["reasoningText"], "思考")
        self.assertEqual(message["assistantVariants"], [{"id": "v1", "text": "旧版", "reasoningText": ""}])

    def test_uncommitted_writes_are_not_visible(self):
        self.writer.execute("UPDATE sessions SET title='pending'")
        self.assertEqual(inspector.read_conversations(self.path)["sessions"][0]["title"], "截图复现")

    def test_reader_does_not_modify_database_or_wal(self):
        files = [self.path, Path(str(self.path) + "-wal")]
        before = [p.read_bytes() for p in files]
        inspector.read_conversations(self.path, "ABC")
        self.assertEqual([p.read_bytes() for p in files], before)

    def test_missing_id_and_file_fail_without_creating_data(self):
        with self.assertRaises(ValueError):
            inspector.read_conversations(self.path, "missing")
        missing = self.path.parent / "missing.sqlite"
        with self.assertRaises(sqlite3.OperationalError):
            inspector.read_conversations(missing)
        self.assertFalse(missing.exists())


if __name__ == "__main__":
    unittest.main()
