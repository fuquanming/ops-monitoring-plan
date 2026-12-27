import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from phase1_audit import analyze_shell_file, audit_project, render_markdown


class AuditToolTests(unittest.TestCase):
    def make_project(self, files):
        temp = tempfile.TemporaryDirectory()
        root = Path(temp.name)
        for name, content in files.items():
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
        self.addCleanup(temp.cleanup)
        return root

    def test_detects_function_definition(self):
        root = self.make_project({"a.sh": "hello() {\n  echo hi\n}\n"})
        result = analyze_shell_file(root / "a.sh", root)
        self.assertEqual([x["name"] for x in result["functions"]], ["hello"])

    def test_detects_static_source_dependency(self):
        root = self.make_project({"main.sh": "source ./lib/common.sh\n", "lib/common.sh": "echo ok\n"})
        result = audit_project(root, run_syntax=False)
        self.assertEqual(len(result["dependency_edges"]), 1)
        self.assertEqual(result["dependency_edges"][0]["resolved"], "lib/common.sh")

    def test_marks_dynamic_source_unresolved(self):
        root = self.make_project({"main.sh": "source \"$BASE/lib.sh\"\n"})
        result = audit_project(root, run_syntax=False)
        self.assertEqual(len(result["unresolved_source_references"]), 1)

    def test_detects_eval(self):
        root = self.make_project({"a.sh": "eval \"$COMMAND\"\n"})
        result = analyze_shell_file(root / "a.sh", root)
        self.assertEqual(result["eval_lines"], [1])

    def test_detects_side_effect_command(self):
        root = self.make_project({"a.sh": "rm -f /tmp/example\nsystemctl restart demo\n"})
        result = analyze_shell_file(root / "a.sh", root)
        commands = {x["command"] for x in result["side_effect_commands"]}
        self.assertIn("rm", commands)
        self.assertIn("systemctl", commands)

    def test_detects_redirection_target(self):
        root = self.make_project({"a.sh": "printf hi > /tmp/out.txt\n"})
        result = analyze_shell_file(root / "a.sh", root)
        self.assertEqual(result["file_write_redirections"][0]["target"], "/tmp/out.txt")

    def test_counts_files_and_extensions(self):
        root = self.make_project({"a.sh": "echo a\n", "b.md": "hello\n", "c.json": "{}\n"})
        result = audit_project(root, run_syntax=False)
        self.assertEqual(result["asset_summary"]["total_files"], 3)
        self.assertEqual(result["asset_summary"]["shell_files"], 1)

    def test_excludes_docs_temp_by_default(self):
        root = self.make_project({"a.sh": "echo a\n", "docs/temp/note.md": "analysis draft\n"})
        result = audit_project(root, run_syntax=False)
        self.assertEqual(result["asset_summary"]["total_files"], 1)

    def test_markdown_report_is_generated(self):
        root = self.make_project({"a.sh": "echo hi\n"})
        report = audit_project(root, run_syntax=False)
        markdown = render_markdown(report)
        self.assertIn("代码资产与依赖关系审计报告", markdown)
        self.assertIn("分析限制", markdown)

    def test_nonexistent_source_raises(self):
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaises(ValueError):
                audit_project(Path(temp) / "missing", run_syntax=False)

    def test_ignores_comment_eval(self):
        root = self.make_project({"a.sh": "# eval dangerous\necho safe # eval also comment\n"})
        result = analyze_shell_file(root / "a.sh", root)
        self.assertEqual(result["eval_lines"], [])

    def test_handles_empty_shell_file(self):
        root = self.make_project({"empty.sh": ""})
        result = analyze_shell_file(root / "empty.sh", root)
        self.assertEqual(result["line_count"], 0)
        self.assertEqual(result["functions"], [])

    def test_syntax_check_passes_for_valid_script(self):
        root = self.make_project({"ok.sh": "#!/usr/bin/env bash\nset -euo pipefail\necho ok\n"})
        result = audit_project(root, run_syntax=True)
        self.assertEqual(result["bash_syntax_checks"][0]["status"], "PASS")


if __name__ == "__main__":
    unittest.main(verbosity=2)
