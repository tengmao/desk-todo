"""End-to-end tests use disposable databases; the user's task database is never opened."""

import contextlib
import datetime as dt
import json
import os
from pathlib import Path
import runpy
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[2] / "Scripts" / "weekly_report.py"


def epoch(value):
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


class WeeklyReportScriptTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.database = self.root / "tasks ?#.sqlite3"
        self.directory = self.root / "reports"
        self.input = self.root / "input.json"

    def run_cli(self, *arguments):
        return subprocess.run([sys.executable, str(SCRIPT), *map(str, arguments)],
                              capture_output=True, text=True, check=False)

    def context(self, as_of="2026-12-04T18:00:00+08:00", *extra):
        result = self.run_cli("context", "--database", self.database, "--as-of", as_of, *extra)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def make_database(self, old=False):
        with contextlib.closing(sqlite3.connect(self.database)) as db, db:
            optional = "" if old else ", due_at REAL, deleted_at REAL"
            db.execute("CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL, "
                       "created_at REAL NOT NULL, completed_at REAL, position INTEGER NOT NULL" + optional + ")")
            db.execute("CREATE TABLE completions (id INTEGER PRIMARY KEY, task_id TEXT, completed_at REAL)")

    def task(self, key, created="2026-11-30T00:00:00+08:00", completed=None, due=None, deleted=None, old=False):
        with contextlib.closing(sqlite3.connect(self.database)) as db, db:
            values = [key, "任务 " + key, epoch(created), epoch(completed) if completed else None, 0]
            if old:
                db.execute("INSERT INTO tasks VALUES (?, ?, ?, ?, ?)", values)
            else:
                values.extend([epoch(due) if due else None, epoch(deleted) if deleted else None])
                db.execute("INSERT INTO tasks VALUES (?, ?, ?, ?, ?, ?, ?)", values)

    def completion(self, key, when):
        with contextlib.closing(sqlite3.connect(self.database)) as db, db:
            db.execute("INSERT INTO completions (task_id, completed_at) VALUES (?, ?)", (key, epoch(when)))

    def report(self, **changes):
        value = {"version": 1, "weekStart": "2026-11-30",
                 "generatedAt": "2026-12-04T18:01:00+08:00", "coverageEnd": "2026-12-04T18:00:00+08:00",
                 "overview": "本周已完成核心工作。", "accomplishments": [
                     {"project": "ToDo", "title": "周报", "detail": "支持中文内容。", "sources": [
                         "codex://threads/123e4567-e89b-12d3-a456-426614174000", "https://example.com/report"]}],
                 "inProgress": [], "nextWeek": [], "limitations": ["待办为采集时快照。"],
                 "todoCounts": {"created": 4, "completed": 3, "pending": 2, "overdue": 1}}
        value.update(changes)
        return value

    def publish(self, report):
        self.input.write_text(json.dumps(report, ensure_ascii=False), encoding="utf-8")
        return self.run_cli("publish", "--input", self.input, "--directory", self.directory)

    def test_context_half_open_completion_history_reopened_deduplicated_and_trash_excluded(self):
        self.make_database()
        self.task("before", created="2026-11-29T23:59:59+08:00")
        self.task("start", due="2026-12-04T18:00:00+08:00")
        self.task("reopened", created="2026-11-25T12:00:00+08:00", due="2026-12-01T00:00:00+08:00")
        self.task("done", completed="2026-12-04T17:59:59+08:00")
        self.task("end", created="2026-12-04T18:00:00+08:00")
        self.task("trash", deleted="2026-12-04T10:00:00+08:00")
        self.completion("reopened", "2026-11-30T00:00:00+08:00")
        self.completion("reopened", "2026-12-03T10:00:00+08:00")
        self.completion("done", "2026-12-04T17:59:59+08:00")
        self.completion("before", "2026-11-29T23:59:59+08:00")
        self.completion("end", "2026-12-04T18:00:00+08:00")
        self.completion("trash", "2026-12-01T12:00:00+08:00")
        result = self.context()
        self.assertTrue(result["todoAvailable"])
        self.assertEqual(result["todoCounts"], {"created": 2, "completed": 2, "pending": 4, "overdue": 2})
        self.assertEqual({item["id"] for item in result["created"]}, {"start", "done"})
        completed = {item["id"]: item for item in result["completed"]}
        self.assertEqual(set(completed), {"reopened", "done"})
        self.assertIsNone(completed["reopened"]["completedAt"])
        self.assertEqual(completed["reopened"]["completedInPeriod"], "2026-12-03T10:00:00+08:00")
        self.assertEqual(result["snapshotCapturedAt"], "2026-12-04T18:00:00+08:00")

    def test_old_schema_is_read_without_migration_or_file_changes(self):
        self.make_database(old=True)
        self.task("legacy", old=True)
        before = self.database.read_bytes()
        self.database.chmod(0o444)
        result = self.context()
        self.assertTrue(result["todoAvailable"])
        self.assertEqual(result["todoCounts"], {"created": 1, "completed": 0, "pending": 1, "overdue": 0})
        self.assertIsNone(result["pending"][0]["dueAt"])
        self.assertEqual(self.database.read_bytes(), before)
        self.assertEqual({p.name for p in self.root.iterdir()}, {self.database.name})

    def test_missing_or_corrupt_database_is_unavailable_not_zero(self):
        for contents in (None, b"not a database"):
            if contents is not None:
                self.database.write_bytes(contents)
            result = self.context()
            self.assertFalse(result["todoAvailable"])
            self.assertTrue(result["todoError"])
            self.assertNotIn("todoCounts", result)
            self.assertEqual(result["created"], [])
            self.assertEqual(result["completed"], [])
            self.assertEqual(result["pending"], [])
            if contents is None:
                self.assertFalse(self.database.exists())

    def test_incomplete_schema_is_unavailable_and_unchanged(self):
        with contextlib.closing(sqlite3.connect(self.database)) as db, db:
            db.execute("CREATE TABLE tasks (id TEXT)")
        before = self.database.read_bytes()
        self.assertFalse(self.context()["todoAvailable"])
        self.assertEqual(self.database.read_bytes(), before)

    def test_shanghai_monday_and_year_rollover(self):
        for as_of, expected in [("2026-11-29T15:59:59Z", "2026-11-23"),
                                ("2026-11-29T16:00:00Z", "2026-11-30"),
                                ("2027-01-01T00:00:00Z", "2026-12-28"),
                                ("2027-01-03T16:00:00Z", "2027-01-04")]:
            with self.subTest(as_of=as_of):
                self.assertEqual(self.context(as_of)["weekStart"], expected)

    def test_past_week_coverage_stops_at_next_monday_but_pending_remains_current(self):
        self.make_database()
        self.task("older", created="2026-11-30T00:00:00+08:00")
        self.task("newer", created="2026-12-07T00:00:00+08:00")
        self.completion("older", "2026-12-06T23:59:59+08:00")
        self.completion("newer", "2026-12-07T00:00:00+08:00")
        result = self.context("2026-12-09T18:00:00+08:00", "--week-start", "2026-11-30")
        self.assertEqual(result["coverageEnd"], "2026-12-07T00:00:00+08:00")
        self.assertEqual(result["todoCounts"], {"created": 1, "completed": 1, "pending": 2, "overdue": 0})

    def test_context_rejects_naive_invalid_or_future_period(self):
        for extra in [("--as-of", "2026-12-04T18:00:00"),
                      ("--as-of", "2026-02-30T00:00:00Z"),
                      ("--as-of", "2026-12-04T10:00:00Z", "--week-start", "2026-12-01"),
                      ("--as-of", "2026-12-04T10:00:00Z", "--week-start", "2026-12-07")]:
            result = self.run_cli("context", "--database", self.database, *extra)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(self.database.exists())

    def test_publish_round_trip_replaces_only_requested_week(self):
        report = self.report()
        result = self.publish(report)
        self.assertEqual(result.returncode, 0, result.stderr)
        target = self.directory / "2026-11-30.json"
        self.assertEqual(json.loads(target.read_text(encoding="utf-8")), report)
        report["overview"] = "更新后的周报"
        result = self.publish(report)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(target.read_text(encoding="utf-8"))["overview"], "更新后的周报")
        self.assertEqual({p.name for p in self.directory.iterdir()}, {"2026-11-30.json"})

    def test_invalid_publish_preserves_previous_file(self):
        self.assertEqual(self.publish(self.report()).returncode, 0)
        target = self.directory / "2026-11-30.json"
        before = target.read_bytes()
        invalid = [{"version": 2}, {"version": True}, {"weekStart": "2026-12-01"},
                   {"weekStart": "2026-11-23"}, {"weekStart": "../other"},
                   {"generatedAt": "2026-12-04T18:00:00"},
                   {"generatedAt": "2026-12-04T09:59:00Z"},
                   {"coverageEnd": "2026-11-29T23:59:59+08:00"},
                   {"coverageEnd": "2026-12-07T00:00:01+08:00"},
                   {"overview": 12}, {"limitations": [False]}, {"accomplishments": [{}]},
                   {"todoCounts": {"created": -1, "completed": 0, "pending": 0, "overdue": 0}},
                   {"todoCounts": {"created": 0, "completed": 0, "pending": 1, "overdue": 2}},
                   {"todoCounts": {"created": True, "completed": 0, "pending": 0, "overdue": 0}}]
        for changes in invalid:
            with self.subTest(changes=changes):
                result = self.publish(self.report(**changes))
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(target.read_bytes(), before)
                self.assertEqual({p.name for p in self.directory.iterdir()}, {target.name})

    def test_invalid_json_and_oversize_preserve_existing_report(self):
        self.assertEqual(self.publish(self.report()).returncode, 0)
        target = self.directory / "2026-11-30.json"
        before = target.read_bytes()
        for payload in (b"{", b"\xff", b" " * 1_048_577,
                        b'{"version":1,"version":2}', b'{"value":NaN}'):
            self.input.write_bytes(payload)
            result = self.run_cli("publish", "--input", self.input, "--directory", self.directory)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(target.read_bytes(), before)

    def test_publish_rejects_executable_links_and_url_credentials(self):
        for source in ["file:///tmp/run.sh", "javascript:alert(1)", "http://example.com", "https://user:secret@example.com",
                       "https:///missing-host", "https://example.com\n/path", "codex://run/foo", "codex://threads/invalid",
                       "codex://threads/123e4567-e89b-12d3-a456-426614174000?exec=bad"]:
            report = self.report()
            report["accomplishments"][0]["sources"] = [source]
            with self.subTest(source=source):
                result = self.publish(report)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.directory.exists())
                self.assertNotIn("secret", result.stderr)

    def test_publish_accepts_full_week_boundary_and_absent_counts(self):
        report = self.report(generatedAt="2026-12-07T00:00:00.123+08:00", coverageEnd="2026-12-07T00:00:00+08:00")
        report.pop("todoCounts")
        result = self.publish(report)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_io_failure_before_atomic_replace_preserves_previous_report_and_cleans_temporary(self):
        self.assertEqual(self.publish(self.report()).returncode, 0)
        target = self.directory / "2026-11-30.json"
        before = target.read_bytes()
        self.input.write_text(json.dumps(self.report(overview="Replacement")), encoding="utf-8")
        script = runpy.run_path(str(SCRIPT))
        for boundary in ("fsync", "replace"):
            with self.subTest(boundary=boundary), mock.patch("os." + boundary, side_effect=OSError("disk failure")):
                with self.assertRaises(OSError):
                    script["publish"](self.input, self.directory)
            self.assertEqual(target.read_bytes(), before)
            self.assertEqual({p.name for p in self.directory.iterdir()}, {target.name})

    def test_timestamps_reject_out_of_range_timezone_minutes(self):
        result = self.publish(self.report(generatedAt="2026-12-04T23:00:00+08:99"))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.directory.exists())

    def test_publish_accepts_antigravity_conversation_and_git_sources(self):
        report = self.report()
        report["accomplishments"][0]["sources"] = [
            "conversation://11111111-2222-3333-4444-555555555555",
            "git://desk-todo/4b81b16",
            "https://github.com/tengmao/desk-todo"
        ]
        result = self.publish(report)
        self.assertEqual(result.returncode, 0, result.stderr)

        for bad in ["conversation://invalid", "git://desk-todo/nothex!", "git://../escape/1234567"]:
            bad_report = self.report()
            bad_report["accomplishments"][0]["sources"] = [bad]
            with self.subTest(bad=bad):
                self.assertNotEqual(self.publish(bad_report).returncode, 0)

    def test_context_collects_local_git_commits_within_half_open_week_and_author_filter(self):
        self.make_database()
        repos_root = self.root / "work"
        repo = repos_root / "sample-app"
        repo.mkdir(parents=True)
        env = {**dict(os.environ), "GIT_AUTHOR_NAME": "Alice", "GIT_AUTHOR_EMAIL": "alice@example.com",
               "GIT_COMMITTER_NAME": "Alice", "GIT_COMMITTER_EMAIL": "alice@example.com"}

        def git(*args, extra_env=None):
            run_env = {**env, **(extra_env or {})}
            proc = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, env=run_env, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)

        git("init", "-b", "main")
        (repo / "README.md").write_text("v1\n", encoding="utf-8")
        git("add", "README.md")
        git("commit", "-m", "Before week", extra_env={"GIT_AUTHOR_DATE": "2026-11-29T23:59:59+08:00",
                                                       "GIT_COMMITTER_DATE": "2026-11-29T23:59:59+08:00"})
        (repo / "README.md").write_text("v2\n", encoding="utf-8")
        git("add", "README.md")
        git("commit", "-m", "In week feature", extra_env={"GIT_AUTHOR_DATE": "2026-12-02T10:00:00+08:00",
                                                          "GIT_COMMITTER_DATE": "2026-12-02T10:00:00+08:00"})
        (repo / "README.md").write_text("v3\n", encoding="utf-8")
        git("add", "README.md")
        git("commit", "-m", "Teammate commit", extra_env={"GIT_AUTHOR_NAME": "Bob", "GIT_AUTHOR_EMAIL": "bob@example.com",
                                                          "GIT_COMMITTER_NAME": "Bob", "GIT_COMMITTER_EMAIL": "bob@example.com",
                                                          "GIT_AUTHOR_DATE": "2026-12-03T10:00:00+08:00",
                                                          "GIT_COMMITTER_DATE": "2026-12-03T10:00:00+08:00"})

        result = self.context("2026-12-04T18:00:00+08:00", "--git-root", repos_root, "--git-author", "alice@example.com")
        activity = result["gitActivity"]
        self.assertEqual(activity["scannedRepoCount"], 1)
        self.assertEqual(len(activity["activeRepos"]), 1)
        commits = activity["activeRepos"][0]["commits"]
        self.assertEqual([c["subject"] for c in commits], ["In week feature"])
        self.assertTrue(commits[0]["source"].startswith("git://sample-app/"))

    def test_publish_validates_optional_weekly_focus(self):
        report = self.report(weeklyFocus=[
            {"project": "web-app", "title": "推进 UI 验收", "detail": "核对测试文件与生产构建。",
             "dueAt": "2026-12-09T18:00:00+08:00", "sources": ["git://web-app/a1d8817"]},
            {"project": "ToDo 任务", "title": "复核待办", "detail": "清理逾期项。", "sources": []}
        ])
        self.assertEqual(self.publish(report).returncode, 0)

        for bad in [
            "not-a-list",
            [{"project": "web-app", "title": "   ", "detail": "empty title", "sources": []}],
            [{"project": "web-app", "title": "bad due", "detail": "d", "dueAt": "2026-12-09", "sources": []}],
            [{"project": "web-app", "title": "bad src", "detail": "d", "sources": ["javascript:alert(1)"]}]
        ]:
            with self.subTest(bad=bad):
                self.assertNotEqual(self.publish(self.report(weeklyFocus=bad)).returncode, 0)


if __name__ == "__main__":
    unittest.main()
