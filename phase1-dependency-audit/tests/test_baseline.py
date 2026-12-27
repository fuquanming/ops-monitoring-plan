import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from check_baseline import compare, create_baseline


class BaselineTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "project"
        self.root.mkdir()
        (self.root / "one.sh").write_text("echo one\n", encoding="utf-8")
        self.baseline_file = Path(self.temp.name) / "baseline.json"
        self.baseline_file.write_text(json.dumps(create_baseline(self.root)), encoding="utf-8")

    def test_unchanged_project_passes(self):
        self.assertEqual(compare(self.root, self.baseline_file)["status"], "PASS")

    def test_modified_file_is_detected(self):
        (self.root / "one.sh").write_text("echo changed\n", encoding="utf-8")
        result = compare(self.root, self.baseline_file)
        self.assertEqual(result["status"], "DRIFT")
        self.assertEqual(result["changed"], ["one.sh"])

    def test_added_file_is_detected(self):
        (self.root / "new.txt").write_text("new\n", encoding="utf-8")
        self.assertEqual(compare(self.root, self.baseline_file)["added"], ["new.txt"])

    def test_removed_file_is_detected(self):
        (self.root / "one.sh").unlink()
        self.assertEqual(compare(self.root, self.baseline_file)["removed"], ["one.sh"])

    def test_docs_temp_is_excluded_by_default(self):
        temp_doc = self.root / "docs" / "temp" / "note.md"
        temp_doc.parent.mkdir(parents=True)
        temp_doc.write_text("analysis draft\n", encoding="utf-8")
        self.assertEqual(compare(self.root, self.baseline_file)["status"], "PASS")
        self.assertNotIn("docs/temp/note.md", create_baseline(self.root)["files"])

    def test_custom_excluded_prefix_is_ignored(self):
        scratch = self.root / "scratch" / "draft.txt"
        scratch.parent.mkdir(parents=True)
        scratch.write_text("draft\n", encoding="utf-8")
        result = compare(self.root, self.baseline_file, excluded_prefixes=("docs/temp/", "scratch/"))
        self.assertEqual(result["status"], "PASS")


if __name__ == "__main__":
    unittest.main(verbosity=2)
