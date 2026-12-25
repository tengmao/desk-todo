"""Unit tests for Scripts/setup.py and weekly_report.py --config integration."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO_DIR = Path(__file__).resolve().parents[2]
SETUP_SCRIPT = REPO_DIR / "Scripts" / "setup.py"
WEEKLY_SCRIPT = REPO_DIR / "Scripts" / "weekly_report.py"


class SetupScriptTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.fake_home = self.root / "home"
        self.fake_repo = self.root / "desk-todo"
        self.fake_work = self.root / "work"
        (self.fake_repo / "Scripts").mkdir(parents=True)
        (self.fake_repo / "Scripts" / "weekly_report.py").write_text(
            WEEKLY_SCRIPT.read_text(encoding="utf-8"), encoding="utf-8"
        )
        self.fake_work.mkdir(parents=True)
        (self.fake_home / ".gemini/config").mkdir(parents=True)
        (self.fake_home / ".codex").mkdir(parents=True)

    def run_setup(self, *args):
        return subprocess.run(
            [sys.executable, str(SETUP_SCRIPT),
             "--repo-dir", str(self.fake_repo),
             "--home-dir", str(self.fake_home),
             *map(str, args)],
            capture_output=True, text=True, check=False,
        )

    def test_auto_detects_antigravity_and_codex_and_generates_valid_artifacts(self):
        result = self.run_setup(
            "--git-root", self.fake_work,
            "--git-author", "alice@example.com",
            "--timezone", "Asia/Shanghai",
            "--agent", "auto",
            "--skip-build",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(set(payload["agentsConfigured"]), {"antigravity", "codex"})
        self.assertTrue(payload["smokeCheck"]["ok"])

        local_cfg = json.loads((self.fake_repo / ".desk-todo-local.json").read_text(encoding="utf-8"))
        self.assertEqual(local_cfg["gitRoots"], [str(self.fake_work.resolve())])
        self.assertEqual(local_cfg["gitAuthors"], ["alice@example.com"])

        sidecar_path = self.fake_home / ".gemini/config/sidecars/desk-todo-weekly-report/sidecar.json"
        self.assertTrue(sidecar_path.is_file())
        sidecar = json.loads(sidecar_path.read_text(encoding="utf-8"))
        self.assertEqual(sidecar["builtin"], "schedule")
        self.assertEqual(sidecar["restart_policy"], "always")
        self.assertEqual(sidecar["args"][0], "CRON_TZ=Asia/Shanghai 0 8 * * 1")
        self.assertEqual(sidecar["args"][3], "--")
        self.assertIn("weeklyFocus", sidecar["args"][4])
        self.assertEqual(sidecar["agent_permissions"]["workspace_uris"], [self.fake_repo.resolve().as_uri()])

        codex_prompt = (self.fake_repo / "reports/weekly/.codex-weekly-prompt.txt").read_text(encoding="utf-8")
        self.assertIn("list_threads", codex_prompt)
        self.assertIn("weeklyFocus", codex_prompt)
        self.assertIn(str(self.fake_repo.resolve()), codex_prompt)

        skill_path = self.fake_home / ".agents/skills/desk-todo-weekly-report/SKILL.md"
        self.assertTrue(skill_path.is_file())
        skill_text = skill_path.read_text(encoding="utf-8")
        self.assertIn("name: desk-todo-weekly-report", skill_text)
        self.assertIn("enqueue-todos", skill_text)

    def test_scan_history_flag_persists_preference_and_inbox_path(self):
        result = self.run_setup(
            "--git-root", self.fake_work,
            "--agent", "antigravity",
            "--scan-history",
            "--history-days", "21",
            "--skip-build",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["bootstrapHistoryScan"], {"enabled": True, "days": 21})

        local_cfg = json.loads((self.fake_repo / ".desk-todo-local.json").read_text(encoding="utf-8"))
        self.assertEqual(local_cfg["bootstrapHistoryScan"], {"enabled": True, "days": 21})
        self.assertTrue(local_cfg["inbox"].endswith("DeskTodo/agent-inbox.json"))

    def test_enqueue_todos_validates_deduplicates_and_merges_atomically(self):
        setup_res = self.run_setup("--git-root", self.fake_work, "--agent", "none", "--skip-build")
        self.assertEqual(setup_res.returncode, 0, setup_res.stderr)
        cfg_path = self.fake_repo / ".desk-todo-local.json"

        batch1 = self.root / "batch1.json"
        batch1.write_text(json.dumps({
            "version": 1,
            "items": [
                {
                    "project": "desk-todo",
                    "title": "补充发布说明",
                    "notes": "检查隐私文件清单",
                    "dueAt": "2026-12-28T18:00:00+08:00",
                    "source": "conversation://11111111-2222-3333-4444-555555555555",
                },
                {
                    "id": "custom-1",
                    "title": "确认 CI 流水线状态",
                    "source": "codex://threads/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                },
            ],
        }, ensure_ascii=False), encoding="utf-8")

        res1 = subprocess.run(
            [sys.executable, str(WEEKLY_SCRIPT), "enqueue-todos", "--input", str(batch1), "--config", str(cfg_path)],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res1.returncode, 0, res1.stderr)
        out1 = json.loads(res1.stdout)
        self.assertEqual(out1["enqueued"], 2)
        self.assertEqual(out1["totalPending"], 2)

        # Second call contains 1 duplicate (by auto-generated id) + 1 new item in bare array form.
        batch2 = self.root / "batch2.json"
        batch2.write_text(json.dumps([
            {"project": "desk-todo", "title": "补充发布说明"},
            {"project": "moments", "title": "验证小组件刷新", "source": "git://moments/abc1234"},
        ], ensure_ascii=False), encoding="utf-8")

        res2 = subprocess.run(
            [sys.executable, str(WEEKLY_SCRIPT), "enqueue-todos", "--input", str(batch2), "--config", str(cfg_path)],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(res2.returncode, 0, res2.stderr)
        out2 = json.loads(res2.stdout)
        self.assertEqual(out2["enqueued"], 1)
        self.assertEqual(out2["totalPending"], 3)

        inbox_doc = json.loads(Path(out2["inbox"]).read_text(encoding="utf-8"))
        self.assertEqual(inbox_doc["version"], 1)
        self.assertEqual([item["title"] for item in inbox_doc["items"]],
                         ["补充发布说明", "确认 CI 流水线状态", "验证小组件刷新"])

    def test_enqueue_todos_rejects_invalid_items_without_modifying_inbox(self):
        inbox_path = self.root / "agent-inbox.json"
        bad_input = self.root / "bad.json"

        for payload in (
            [{"title": "   "}],
            [{"title": "Bad date", "dueAt": "2026-12-28 18:00"}],
            [{"title": "Bad source", "source": "javascript:alert(1)"}],
        ):
            bad_input.write_text(json.dumps(payload), encoding="utf-8")
            res = subprocess.run(
                [sys.executable, str(WEEKLY_SCRIPT), "enqueue-todos", "--input", str(bad_input), "--inbox", str(inbox_path)],
                capture_output=True, text=True, check=False,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertFalse(inbox_path.exists())

    def test_dry_run_writes_nothing(self):
        result = self.run_setup("--git-root", self.fake_work, "--agent", "both", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.fake_repo / ".desk-todo-local.json").exists())
        self.assertFalse((self.fake_home / ".gemini/config/sidecars/desk-todo-weekly-report/sidecar.json").exists())


if __name__ == "__main__":
    unittest.main()
