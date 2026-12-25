#!/usr/bin/env python3
"""Read a ToDo snapshot or atomically publish an already-authored weekly report.

Python 3.9+, standard library only. No scheduler, network calls or task mutations.
`context` activity uses [Monday, coverageEnd); pending is the current database
snapshot, even when --week-start selects a past week. --as-of is a clock override
for testing, not a way to reconstruct historical task state.
"""

import argparse
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo


SHANGHAI = ZoneInfo("Asia/Shanghai")
MAX_REPORT_BYTES = 1_048_576
MAX_COMMITS_PER_REPO = 80
DEFAULT_DATABASE = Path.home() / "Library/Application Support/DeskTodo/tasks.sqlite3"
DEFAULT_INBOX = DEFAULT_DATABASE.parent / "agent-inbox.json"
DEFAULT_DIRECTORY = Path(__file__).resolve().parents[1] / "reports/weekly"
ISO_TIMESTAMP = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})", re.ASCII)
UUID_PATTERN = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
THREAD_SOURCE = re.compile(r"codex://threads/" + UUID_PATTERN)
CONVERSATION_SOURCE = re.compile(r"conversation://" + UUID_PATTERN)
GIT_SOURCE = re.compile(r"git://[A-Za-z0-9._-]+/[0-9a-fA-F]{7,40}")
SKIP_SCAN_DIRS = {".build", ".git", ".swiftpm", ".venv", "venv", "node_modules", "dist", "build", "__pycache__"}


def parse_timestamp(value):
    if not isinstance(value, str) or not ISO_TIMESTAMP.fullmatch(value):
        raise ValueError("Timestamps must be ISO 8601 with an explicit time zone.")
    if value[-1] != "Z" and (int(value[-5:-3]) > 23 or int(value[-2:]) > 59):
        raise ValueError("Invalid timestamp time zone.")
    try:
        return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise ValueError("Invalid calendar timestamp.") from None


def parse_week_start(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        raise ValueError("weekStart must be a Monday in YYYY-MM-DD format.")
    try:
        day = dt.date.fromisoformat(value)
    except ValueError:
        raise ValueError("Invalid weekStart date.") from None
    if day.weekday() != 0:
        raise ValueError("weekStart must be a Monday.")
    return dt.datetime.combine(day, dt.time(), tzinfo=SHANGHAI)


def iso(value):
    return value.astimezone(SHANGHAI).isoformat()


def timestamp_from_database(value):
    if value is None:
        return None
    if not isinstance(value, (float, int)) or not math.isfinite(value):
        raise ValueError("Invalid task timestamp.")
    return iso(dt.datetime.fromtimestamp(value, tz=SHANGHAI))


def task_json(row):
    if not isinstance(row["id"], str) or not isinstance(row["title"], str):
        raise ValueError("Invalid task fields.")
    item = {"id": row["id"], "title": row["title"],
            "createdAt": timestamp_from_database(row["created_at"]),
            "completedAt": timestamp_from_database(row["completed_at"]),
            "dueAt": timestamp_from_database(row["due_at"])}
    keys = row.keys()
    if "notes" in keys and isinstance(row["notes"], str) and row["notes"].strip():
        item["notes"] = row["notes"]
    if "recurrence" in keys and isinstance(row["recurrence"], str) and row["recurrence"].strip():
        item["recurrence"] = row["recurrence"]
    return item


def read_tasks(database, start, end, captured_at):
    """One deferred read transaction; never initializes or upgrades the database."""
    database = database.expanduser().resolve()
    if not database.is_file():
        raise ValueError("ToDo database is missing or is not a readable file.")
    connection = sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=2, isolation_level=None)
    connection.row_factory = sqlite3.Row
    try:
        connection.execute("PRAGMA query_only = ON")
        connection.execute("BEGIN")
        columns = {row["name"] for row in connection.execute("PRAGMA table_info(tasks)")}
        history_columns = {row["name"] for row in connection.execute("PRAGMA table_info(completions)")}
        if not {"id", "title", "created_at", "completed_at"}.issubset(columns) or not {"task_id", "completed_at"}.issubset(history_columns):
            raise ValueError("ToDo database schema is unsupported; task history could not be read.")
        # Only these fixed, schema-derived fragments are interpolated. Dates are bound.
        due = "t.due_at" if "due_at" in columns else "NULL"
        notes = "t.notes" if "notes" in columns else "NULL"
        recurrence = "t.recurrence" if "recurrence" in columns else "NULL"
        active = "t.deleted_at IS NULL" if "deleted_at" in columns else "1 = 1"
        fields = ("t.id, t.title, t.created_at, t.completed_at, "
                  + due + " AS due_at, " + notes + " AS notes, " + recurrence + " AS recurrence")
        bounds = (start.timestamp(), end.timestamp())
        created = [task_json(row) for row in connection.execute(
            "SELECT " + fields + " FROM tasks t WHERE " + active +
            " AND t.created_at >= ? AND t.created_at < ? ORDER BY t.created_at DESC, t.id", bounds)]
        # MAX + GROUP BY counts distinct tasks and retains the latest in-period
        # completion even if the task has since been reopened.
        completed = []
        for row in connection.execute(
                "SELECT " + fields + ", c.completed_in_period FROM tasks t JOIN "
                "(SELECT task_id, MAX(completed_at) AS completed_in_period FROM completions "
                "WHERE completed_at >= ? AND completed_at < ? GROUP BY task_id) c "
                "ON c.task_id = t.id WHERE " + active + " ORDER BY c.completed_in_period DESC, t.id", bounds):
            item = task_json(row)
            item["completedInPeriod"] = timestamp_from_database(row["completed_in_period"])
            completed.append(item)
        pending_rows = list(connection.execute(
            "SELECT " + fields + " FROM tasks t WHERE " + active +
            " AND t.completed_at IS NULL ORDER BY due_at IS NULL, due_at, t.created_at, t.id"))
        pending = [task_json(row) for row in pending_rows]
        overdue = sum(row["due_at"] is not None and row["due_at"] <= captured_at.timestamp() for row in pending_rows)
        return {"todoAvailable": True,
                "todoCounts": {"created": len(created), "completed": len(completed), "pending": len(pending), "overdue": overdue},
                "created": created, "completed": completed, "pending": pending}
    finally:
        # Closing rolls back the read transaction. No COMMIT or other write needed.
        connection.close()


def discover_git_repos(roots, max_depth=3):
    repos = []
    seen = set()
    seen_common = set()

    def walk(directory, depth):
        try:
            resolved = directory.expanduser().resolve()
        except OSError:
            return
        if not resolved.is_dir() or resolved in seen:
            return
        if (resolved / ".git").exists():
            seen.add(resolved)
            common_key = str(resolved)
            try:
                proc = subprocess.run(["git", "-C", str(resolved), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                      capture_output=True, text=True, timeout=3, check=False)
                if proc.returncode == 0 and proc.stdout.strip():
                    common_key = proc.stdout.strip()
            except (OSError, subprocess.SubprocessError):
                pass
            if common_key not in seen_common:
                seen_common.add(common_key)
                repos.append(resolved)
        if depth >= max_depth:
            return
        try:
            entries = sorted(resolved.iterdir(), key=lambda p: p.name.lower())
        except OSError:
            return
        for entry in entries:
            if entry.is_dir() and not entry.is_symlink() and entry.name not in SKIP_SCAN_DIRS and not entry.name.startswith("."):
                walk(entry, depth + 1)

    for root in roots:
        walk(Path(root), 0)
    return repos


def repo_project_name(repo_path):
    try:
        remote = subprocess.run(["git", "-C", str(repo_path), "remote", "get-url", "origin"],
                                capture_output=True, text=True, timeout=3, check=False)
        if remote.returncode == 0:
            url = remote.stdout.strip().rstrip("/")
            if url:
                tail = url.rsplit("/", 1)[-1].rsplit(":", 1)[-1]
                if tail.endswith(".git"):
                    tail = tail[:-4]
                if re.fullmatch(r"[A-Za-z0-9._-]+", tail):
                    return tail
    except (OSError, subprocess.SubprocessError):
        pass
    safe = re.sub(r"[^A-Za-z0-9._-]+", "-", repo_path.name).strip("-")
    return safe or "repo"


def read_git_activity(roots, start, end, authors=None):
    repos = discover_git_repos(roots)
    author_filters = [value.lower() for value in (authors or []) if value and value.strip()]
    start_ts = start.timestamp()
    end_ts = end.timestamp()
    # Widen git --after/--before by 1 day and filter exact half-open [start, end) in Python.
    after_arg = (start - dt.timedelta(days=1)).isoformat()
    before_arg = (end + dt.timedelta(days=1)).isoformat()
    results = []
    errors = []
    for repo in repos:
        project = repo_project_name(repo)
        try:
            branch_proc = subprocess.run(["git", "-C", str(repo), "rev-parse", "--abbrev-ref", "HEAD"],
                                         capture_output=True, text=True, timeout=3, check=False)
            branch = branch_proc.stdout.strip() if branch_proc.returncode == 0 else ""
            log_proc = subprocess.run(
                ["git", "-C", str(repo), "log", "--all", "--no-merges",
                 "--after=" + after_arg, "--before=" + before_arg,
                 "--shortstat", "--format=%x1e%H%x1f%at%x1f%an <%ae>%x1f%s"],
                capture_output=True, text=True, timeout=10, check=False)
            if log_proc.returncode != 0:
                errors.append(project)
                continue
        except (OSError, subprocess.SubprocessError):
            errors.append(project)
            continue

        commits = []
        seen_hashes = set()
        for chunk in log_proc.stdout.split("\x1e"):
            chunk = chunk.strip()
            if not chunk:
                continue
            lines = [line.strip() for line in chunk.splitlines() if line.strip()]
            parts = lines[0].split("\x1f")
            if len(parts) < 4:
                continue
            full_hash, raw_ts, author, subject = parts[0], parts[1], parts[2], parts[3]
            if full_hash in seen_hashes:
                continue
            try:
                ts = float(raw_ts)
            except ValueError:
                continue
            if not (start_ts <= ts < end_ts):
                continue
            if author_filters and not any(f in author.lower() for f in author_filters):
                continue
            seen_hashes.add(full_hash)
            short_hash = full_hash[:7]
            stat = lines[1] if len(lines) > 1 else ""
            entry = {
                "hash": short_hash,
                "date": iso(dt.datetime.fromtimestamp(ts, tz=SHANGHAI)),
                "author": author,
                "subject": subject,
                "source": "git://" + project + "/" + short_hash,
            }
            if stat:
                entry["shortstat"] = stat
            commits.append(entry)
            if len(commits) >= MAX_COMMITS_PER_REPO:
                break

        if commits:
            results.append({
                "project": project,
                "branch": branch,
                "commitCount": len(commits),
                "commits": commits,
            })
    return {"scannedRepoCount": len(repos), "activeRepos": results, "unreadableRepos": errors}


def context(database, as_of=None, week_start=None, git_roots=None, git_authors=None):
    captured = parse_timestamp(as_of).astimezone(SHANGHAI) if as_of else dt.datetime.now(SHANGHAI)
    monday = captured.date() - dt.timedelta(days=captured.weekday())
    start = parse_week_start(week_start or monday.isoformat())
    if captured < start:
        raise ValueError("The requested week starts after --as-of.")
    end = min(captured, start + dt.timedelta(days=7))
    result = {"weekStart": start.date().isoformat(), "coverageEnd": iso(end), "snapshotCapturedAt": iso(captured)}
    try:
        result.update(read_tasks(Path(database), start, end, captured))
    except (OSError, sqlite3.Error, ValueError, OverflowError) as error:
        # Never print SQL, task contents or OS connection details in diagnostics.
        reason = str(error) if type(error) is ValueError else "ToDo database could not be opened or read."
        result.update(todoAvailable=False, todoError=reason, created=[], completed=[], pending=[])
    if git_roots:
        result["gitActivity"] = read_git_activity(git_roots, start, end, git_authors)
    return result


def safe_source(value):
    if not isinstance(value, str) or not value or any(character.isspace() or ord(character) < 32 or ord(character) == 127 for character in value):
        return False
    if THREAD_SOURCE.fullmatch(value) or CONVERSATION_SOURCE.fullmatch(value) or GIT_SOURCE.fullmatch(value):
        return True
    try:
        parts = urlsplit(value)
        return (parts.scheme == "https" and bool(parts.hostname) and parts.username is None
                and parts.password is None and "\\" not in value
                and (parts.port is None or 1 <= parts.port <= 65535))
    except ValueError:
        return False


def validate_report(report):
    if not isinstance(report, dict) or type(report.get("version")) is not int or report["version"] != 1:
        raise ValueError("Report version must be 1.")
    start = parse_week_start(report.get("weekStart"))
    generated = parse_timestamp(report.get("generatedAt"))
    end = parse_timestamp(report.get("coverageEnd"))
    if not start <= end <= start + dt.timedelta(days=7):
        raise ValueError("coverageEnd does not belong to the report week.")
    if generated < end:
        raise ValueError("generatedAt must not precede coverageEnd.")
    if not isinstance(report.get("overview"), str):
        raise ValueError("overview must be a string.")
    for section in ("accomplishments", "inProgress", "nextWeek"):
        items = report.get(section)
        if not isinstance(items, list):
            raise ValueError(section + " must be an array.")
        for item in items:
            if not isinstance(item, dict) or not all(isinstance(item.get(key), str) for key in ("project", "title", "detail")):
                raise ValueError(section + " items require project, title and detail strings.")
            if not isinstance(item.get("sources"), list) or not all(safe_source(value) for value in item["sources"]):
                raise ValueError(section + " sources must be safe HTTPS, Antigravity conversation, Git commit or Codex thread URLs without credentials.")
    if "weeklyFocus" in report:
        focus_items = report["weeklyFocus"]
        if not isinstance(focus_items, list):
            raise ValueError("weeklyFocus must be an array.")
        for item in focus_items:
            if not isinstance(item, dict) or not all(isinstance(item.get(key), str) for key in ("project", "title", "detail")):
                raise ValueError("weeklyFocus items require project, title and detail strings.")
            if not item["title"].strip():
                raise ValueError("weeklyFocus item title must not be empty.")
            if not isinstance(item.get("sources"), list) or not all(safe_source(value) for value in item["sources"]):
                raise ValueError("weeklyFocus sources must be safe HTTPS, Antigravity conversation, Git commit or Codex thread URLs without credentials.")
            if item.get("dueAt") is not None:
                parse_timestamp(item["dueAt"])
    if not isinstance(report.get("limitations"), list) or not all(isinstance(value, str) for value in report["limitations"]):
        raise ValueError("limitations must be an array of strings.")
    if "todoCounts" in report:
        counts = report["todoCounts"]
        if not isinstance(counts, dict) or any(type(counts.get(key)) is not int or counts[key] < 0
                                               for key in ("created", "completed", "pending", "overdue")):
            raise ValueError("todoCounts requires four nonnegative integer counts.")
        if counts["overdue"] > counts["pending"]:
            raise ValueError("The overdue count cannot exceed pending tasks.")


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Report JSON contains duplicate keys.")
        result[key] = value
    return result


def invalid_constant(_value):
    raise ValueError("Report JSON contains a non-finite number.")


def publish(input_path, directory):
    # Read only up to the limit, even for a very large input file.
    with Path(input_path).expanduser().open("rb") as file:
        raw = file.read(MAX_REPORT_BYTES + 1)
    if len(raw) > MAX_REPORT_BYTES:
        raise ValueError("Report exceeds the 1 MiB size limit.")
    try:
        report = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except (UnicodeError, json.JSONDecodeError):
        raise ValueError("Report input is not valid UTF-8 JSON.") from None
    validate_report(report)
    data = (json.dumps(report, ensure_ascii=False, indent=2, allow_nan=False) + "\n").encode("utf-8")
    if len(data) > MAX_REPORT_BYTES:
        raise ValueError("Formatted report exceeds the 1 MiB size limit.")
    directory = Path(directory).expanduser().resolve()
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / (report["weekStart"] + ".json")
    temporary = None
    try:
        # Same-directory replace is atomic: the app sees either complete version.
        with tempfile.NamedTemporaryFile(mode="wb", prefix=".weekly-", suffix=".tmp", dir=directory, delete=False) as file:
            temporary = Path(file.name)
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temporary, target)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return target


def normalize_inbox_items(payload):
    if isinstance(payload, list):
        raw_items = payload
    elif isinstance(payload, dict):
        if "version" in payload and (type(payload["version"]) is not int or payload["version"] != 1):
            raise ValueError("Agent inbox version must be 1.")
        raw_items = payload.get("items")
        if not isinstance(raw_items, list):
            raise ValueError("Agent inbox input must be a JSON array or an object with an items array.")
    else:
        raise ValueError("Agent inbox input must be a JSON array or an object with an items array.")

    normalized = []
    for raw in raw_items:
        if not isinstance(raw, dict):
            raise ValueError("Each inbox item must be a JSON object.")
        raw_title = raw.get("title")
        if not isinstance(raw_title, str) or not raw_title.strip():
            raise ValueError("Each inbox item requires a non-empty title string.")
        title = raw_title.strip()

        raw_project = raw.get("project")
        project = None
        if raw_project is not None:
            if not isinstance(raw_project, str):
                raise ValueError("Inbox item project must be a string.")
            project = raw_project.strip() or None

        raw_notes = raw.get("notes")
        notes = None
        if raw_notes is not None:
            if not isinstance(raw_notes, str):
                raise ValueError("Inbox item notes must be a string.")
            notes = raw_notes.strip() or None

        raw_due = raw.get("dueAt")
        due_at = None
        if raw_due is not None:
            parse_timestamp(raw_due)
            due_at = raw_due

        raw_source = raw.get("source")
        source = None
        if raw_source is not None:
            if not safe_source(raw_source):
                raise ValueError("Inbox item source must be a safe HTTPS, Antigravity conversation, Git commit or Codex thread URL without credentials.")
            source = raw_source

        raw_id = raw.get("id")
        if raw_id is not None:
            if not isinstance(raw_id, str) or not raw_id.strip():
                raise ValueError("Inbox item id must be a non-empty string when provided.")
            item_id = raw_id.strip()
        else:
            digest = hashlib.sha256(f"{project or ''}::{title}".encode("utf-8")).hexdigest()[:16]
            item_id = f"inbox-{digest}"

        entry = {"id": item_id, "title": title}
        if project is not None:
            entry["project"] = project
        if notes is not None:
            entry["notes"] = notes
        if due_at is not None:
            entry["dueAt"] = due_at
        if source is not None:
            entry["source"] = source
        normalized.append(entry)
    return normalized


def enqueue_todos(input_path, inbox_path):
    with Path(input_path).expanduser().open("rb") as file:
        raw = file.read(MAX_REPORT_BYTES + 1)
    if len(raw) > MAX_REPORT_BYTES:
        raise ValueError("Agent inbox input exceeds the 1 MiB size limit.")
    try:
        payload = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except (UnicodeError, json.JSONDecodeError):
        raise ValueError("Agent inbox input is not valid UTF-8 JSON.") from None
    incoming = normalize_inbox_items(payload)

    inbox_path = Path(inbox_path).expanduser().resolve()
    existing = []
    if inbox_path.exists():
        with inbox_path.open("rb") as file:
            existing_raw = file.read(MAX_REPORT_BYTES + 1)
        if len(existing_raw) > MAX_REPORT_BYTES:
            raise ValueError("Existing agent inbox exceeds the 1 MiB size limit.")
        try:
            existing_doc = json.loads(existing_raw.decode("utf-8"), object_pairs_hook=unique_object, parse_constant=invalid_constant)
        except (UnicodeError, json.JSONDecodeError):
            raise ValueError("Existing agent inbox is not valid UTF-8 JSON.") from None
        existing = normalize_inbox_items(existing_doc)

    merged = list(existing)
    seen_ids = {item["id"] for item in merged}
    added = 0
    for item in incoming:
        if item["id"] in seen_ids:
            continue
        seen_ids.add(item["id"])
        merged.append(item)
        added += 1

    document = {"version": 1, "items": merged}
    data = (json.dumps(document, ensure_ascii=False, indent=2, allow_nan=False) + "\n").encode("utf-8")
    if len(data) > MAX_REPORT_BYTES:
        raise ValueError("Formatted agent inbox exceeds the 1 MiB size limit.")

    inbox_path.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="wb", prefix=".agent-inbox-", suffix=".tmp", dir=inbox_path.parent, delete=False) as file:
            temporary = Path(file.name)
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temporary, inbox_path)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return {"enqueued": added, "totalPending": len(merged), "inbox": str(inbox_path)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    export = commands.add_parser("context", help="Export read-only ToDo context and optional local Git activity; unavailable data is explicitly marked.")
    export.add_argument("--config", type=Path, help="Optional JSON config file generated by setup.sh (.desk-todo-local.json).")
    export.add_argument("--database", type=Path, default=None)
    export.add_argument("--as-of", help="ISO 8601 clock override with timezone; does not reconstruct past state.")
    export.add_argument("--week-start", help="Monday YYYY-MM-DD; defaults to this week in Asia/Shanghai.")
    export.add_argument("--git-root", action="append", type=Path, default=[], help="Scan local Git repositories under this directory (repeatable).")
    export.add_argument("--git-author", action="append", default=[], help="Case-insensitive substring filter for Git commit authors (repeatable).")
    writer = commands.add_parser("publish", help="Validate and atomically publish <weekStart>.json.")
    writer.add_argument("--config", type=Path, help="Optional JSON config file generated by setup.sh (.desk-todo-local.json).")
    writer.add_argument("--input", type=Path, required=True)
    writer.add_argument("--directory", type=Path, default=None)
    enqueue = commands.add_parser("enqueue-todos", help="Validate and atomically queue suggested ToDo items into agent-inbox.json for DeskTodo to import.")
    enqueue.add_argument("--config", type=Path, help="Optional JSON config file generated by setup.sh (.desk-todo-local.json).")
    enqueue.add_argument("--input", type=Path, required=True)
    enqueue.add_argument("--inbox", type=Path, default=None)
    arguments = parser.parse_args(argv)
    try:
        cfg = {}
        if arguments.config is not None:
            raw_cfg = json.loads(arguments.config.expanduser().read_text(encoding="utf-8"))
            if not isinstance(raw_cfg, dict):
                raise ValueError("Config file must contain a JSON object.")
            cfg = raw_cfg
        if arguments.command == "context":
            database = arguments.database or (Path(cfg["database"]) if cfg.get("database") else DEFAULT_DATABASE)
            git_roots = arguments.git_root or ([Path(p) for p in cfg.get("gitRoots", [])] if cfg.get("gitRoots") else None)
            git_authors = arguments.git_author or (cfg.get("gitAuthors") if cfg.get("gitAuthors") else None)
            result = context(database, arguments.as_of, arguments.week_start,
                             git_roots=git_roots, git_authors=git_authors)
        elif arguments.command == "publish":
            directory = arguments.directory or (Path(cfg["reportsDir"]) if cfg.get("reportsDir") else DEFAULT_DIRECTORY)
            result = {"published": str(publish(arguments.input, directory))}
        else:
            if arguments.inbox is not None:
                inbox = arguments.inbox
            elif cfg.get("inbox"):
                inbox = Path(cfg["inbox"])
            elif cfg.get("database"):
                inbox = Path(cfg["database"]).expanduser().parent / "agent-inbox.json"
            else:
                inbox = DEFAULT_INBOX
            result = enqueue_todos(arguments.input, inbox)
        print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
        return 0
    except (ValueError, OverflowError, OSError) as error:
        message = str(error) if isinstance(error, ValueError) else "Could not read input or publish report; no task data was changed."
        print("weekly_report: " + message, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
