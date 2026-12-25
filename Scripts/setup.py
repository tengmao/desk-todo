#!/usr/bin/env python3
"""One-command initializer for DeskTodo + Antigravity / Codex weekly report integration.

Standard library only (Python 3.9+). Designed so both humans and AI coding agents
(Antigravity, Codex, Claude Code, etc.) can bootstrap DeskTodo in a single idempotent run.
"""

import argparse
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys


REPO_DIR = Path(__file__).resolve().parents[1]
DEFAULT_DB = Path.home() / "Library/Application Support/DeskTodo/tasks.sqlite3"
LOCAL_CONFIG_NAME = ".desk-todo-local.json"


def detect_timezone():
    localtime = Path("/etc/localtime")
    try:
        resolved = str(localtime.resolve())
        marker = "/zoneinfo/"
        if marker in resolved:
            return resolved.split(marker, 1)[1]
    except OSError:
        pass
    return "Asia/Shanghai"


def detect_git_authors():
    authors = []
    for key in ("user.email", "user.name"):
        try:
            proc = subprocess.run(["git", "config", "--global", key],
                                  capture_output=True, text=True, timeout=3, check=False)
            value = proc.stdout.strip()
            if proc.returncode == 0 and value and value not in authors:
                authors.append(value)
        except OSError:
            pass
    return authors


def detect_agents(home):
    found = []
    if (home / ".gemini/config").exists() or (home / ".gemini/antigravity").exists():
        found.append("antigravity")
    if (home / ".codex").exists():
        found.append("codex")
    return found


def check_preflight(skip_build):
    issues = []
    if platform.system() != "Darwin":
        issues.append("DeskTodo 仅支持 macOS（13.0 及以上）。")
    if not skip_build:
        if shutil.which("swift") is None:
            issues.append("未检测到 swift，请先运行 `xcode-select --install` 安装命令行工具。")
    if shutil.which("git") is None:
        issues.append("未检测到 git，请先安装 Xcode Command Line Tools。")
    return issues


def build_antigravity_prompt(repo_dir, config_path, reports_dir):
    return (
        f"Read {repo_dir}/docs/weekly-report-automation.md and generate the Chinese work weekly report "
        "for the just-ended previous calendar week (Monday 00:00 to this Monday 00:00 local reporting timezone). "
        f"1) Run read-only: python3 {repo_dir}/Scripts/weekly_report.py context "
        f"--week-start <previous_monday_YYYY-MM-DD> --config {config_path} "
        "(never open tasks.sqlite3 with TodoStore or mutate any repo/task). "
        "2) List recent Antigravity conversations via ConversationService/ListConversations "
        "(see ~/.gemini/antigravity/builtin/skills/conversations/SKILL.md) and inspect relevant work "
        "conversation transcripts for the target week, excluding personal chats and this weekly report job itself. "
        "3) Merge Git commits, Antigravity conversations, and ToDo tasks into v1 weekly report JSON with verified "
        "git://, conversation://, or https:// sources (no secrets or credentials), AND include weeklyFocus "
        "(3 to 5 highest-priority actionable focus items for the coming week, each with project, concise task-ready "
        "title, actionable detail suitable for pasting to an agent, optional dueAt ISO8601 with timezone, and sources; "
        "ToDo will auto-import weeklyFocus into the task list). "
        f"Publish atomically via python3 {repo_dir}/Scripts/weekly_report.py publish --input <temp_json> "
        f"--directory {reports_dir}, and write matching {reports_dir}/<weekStart>.md (including the weeklyFocus section). "
        "Report the covered week, project summary, weeklyFocus list, and published file paths."
    )


def build_codex_prompt(repo_dir, config_path, reports_dir, timezone):
    return f"""请阅读 {repo_dir}/docs/weekly-report-automation.md，生成刚结束的上一自然周中文工作周报（{timezone}，上周一 00:00 至本周一 00:00 半开区间）：

1. 运行只读脚本采集 ToDo 任务快照（含备注/重复规则）与本机 Git 提交记录：
   python3 {repo_dir}/Scripts/weekly_report.py context --week-start <上一周周一YYYY-MM-DD> --config {config_path}
   （禁止直接写入 tasks.sqlite3 或修改业务仓库。）
2. 通过 Codex 工具 list_projects / list_threads / read_thread 审阅上一自然周活跃的工作聊天，排除私人日常与本周报任务本身。
3. 合并 Git 提交、Codex 工作对话与 ToDo 快照，按项目分组输出符合 v1 schema 的 JSON：
   - accomplishments / inProgress / nextWeek（保留 codex://threads/<UUID>、git://<repo>/<sha> 或安全 https:// 来源，不写入密钥/凭据）
   - weeklyFocus（3–5 条本周工作重点建议：project、简短明确的 title、可直接发给 Agent 的 detail、可选带时区 dueAt、sources；ToDo 客户端将自动去重同步至待办列表）
4. 写入临时文件并调用原子发布器：
   python3 {repo_dir}/Scripts/weekly_report.py publish --input <临时JSON路径> --directory {reports_dir}
   发布成功后同步生成同名 {reports_dir}/<weekStart>.md（包含「本周工作重点建议」章节）。
"""


def build_antigravity_sidecar(repo_dir, config_path, reports_dir, database, home, timezone, cron, display_name):
    prompt = build_antigravity_prompt(repo_dir, config_path, reports_dir)
    return {
        "builtin": "schedule",
        "args": [
            f"CRON_TZ={timezone} {cron}",
            "agentapi",
            "new-conversation",
            "--",
            prompt,
        ],
        "restart_policy": "always",
        "display_name": display_name,
        "description": (
            f"Every Monday ({cron} {timezone}), generates the previous week's Chinese work report "
            "from local Git commits, Antigravity conversations, and ToDo tasks, including weeklyFocus "
            "items auto-imported into DeskTodo."
        ),
        "agent_permissions": {
            "workspace_uris": [repo_dir.as_uri()],
            "access_grants": [
                f"command(python3 {repo_dir}/Scripts/weekly_report.py context)",
                f"command(python3 {repo_dir}/Scripts/weekly_report.py publish)",
                "command(curl -sS -X POST)",
                f"read_file({repo_dir})",
                f"read_file({home / '.gemini/antigravity/brain'})",
                f"read_file({database})",
                f"write_file({reports_dir})",
            ],
        },
    }


def build_shared_skill(repo_dir, config_path, reports_dir):
    return f"""---
name: desk-todo-weekly-report
description: Generate and publish a DeskTodo weekly work report (with weeklyFocus suggestions auto-imported into ToDo) by combining local Git commits, Antigravity or Codex conversations, and read-only ToDo task snapshots. Use whenever the user asks to generate, refresh, or test their ToDo weekly report.
---

# DeskTodo Weekly Report Workflow

1. Read `{repo_dir}/docs/weekly-report-automation.md` for schema and quality rules.
2. Collect read-only ToDo + Git context for the target Monday (`YYYY-MM-DD`):
   ```bash
   python3 "{repo_dir}/Scripts/weekly_report.py" context \\
     --week-start <YYYY-MM-DD> \\
     --config "{config_path}"
   ```
3. Supplement with work conversations from the active agent platform:
   - **Antigravity**: call `ConversationService/ListConversations` and inspect relevant transcripts under `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl` (cite `conversation://<UUID>`).
   - **Codex**: call `list_projects` / `list_threads` / `read_thread` (cite `codex://threads/<UUID>`).
4. Author v1 JSON including `weeklyFocus` (3–5 highest-priority actionable items with `project`, `title`, `detail`, optional `dueAt`, and `sources`) and atomically publish:
   ```bash
   python3 "{repo_dir}/Scripts/weekly_report.py" publish \\
     --input /tmp/desk-todo-weekly-report.json \\
     --directory "{reports_dir}"
   ```
5. Write matching `{reports_dir}/<weekStart>.md`. DeskTodo will automatically display the report and import `weeklyFocus` items into the ToDo list on next refresh (within 15 seconds).

## Queuing Suggested ToDos from Conversations

Never write to `tasks.sqlite3` directly. To safely send extracted ToDos (such as from historical conversation scans or follow-up reviews) into `ToDo.app`:

1. Write a UTF-8 JSON file (`{{"version": 1, "items": [...]}}` or bare array) where each item has `title` and optional `project`, `notes`, `dueAt` (ISO 8601 with timezone), `source` (`conversation://`, `codex://threads/`, `git://`, or `https://`), and `id`.
2. Queue them atomically:
   ```bash
   python3 "{repo_dir}/Scripts/weekly_report.py" enqueue-todos \\
     --input /tmp/desk-todo-inbox.json \\
     --config "{config_path}"
   ```
3. `ToDo.app` imports and deduplicates queued items automatically on launch or within 15 seconds, syncs them via iCloud if enabled, and shows a 4-second Undo banner.
"""


def write_text_file(path, content, dry_run):
    if dry_run:
        print(f"[dry-run] write {path}")
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-dir", type=Path, default=REPO_DIR)
    parser.add_argument("--home-dir", type=Path, default=Path.home())
    parser.add_argument("--git-root", action="append", type=Path, default=[],
                        help="Directory containing local Git projects to include in weekly reports (repeatable).")
    parser.add_argument("--no-git", action="store_true", help="Disable Git repository scanning in weekly reports.")
    parser.add_argument("--git-author", action="append", default=[],
                        help="Filter Git commits by author name/email substring (repeatable; defaults to global git config).")
    parser.add_argument("--agent", choices=["auto", "antigravity", "codex", "both", "none"], default="auto",
                        help="Which AI agent integration(s) to configure.")
    parser.add_argument("--timezone", default=None, help="IANA timezone for weekly schedule (default: host timezone).")
    parser.add_argument("--cron", default="0 8 * * 1", help="5-field cron expression (default: Monday 08:00).")
    parser.add_argument("--sidecar-id", default="desk-todo-weekly-report",
                        help="Antigravity automation identifier (default: desk-todo-weekly-report).")
    parser.add_argument("--display-name", default="DeskTodo Weekly Report",
                        help="Antigravity automation display name.")
    parser.add_argument("--skip-build", action="store_true", help="Skip building dist/ToDo.app.")
    parser.add_argument("--install", action="store_true", help="Copy built dist/ToDo.app into /Applications/ToDo.app.")
    parser.add_argument("--no-skill", action="store_true", help="Skip installing the shared ~/.agents/skills skill.")
    parser.add_argument("--scan-history", action="store_true",
                        help="Record user opt-in to scan recent Antigravity/Codex conversations and generate starter ToDos.")
    parser.add_argument("--history-days", type=int, default=14,
                        help="Lookback window in days when scanning historical conversations for starter ToDos (default: 14).")
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without writing files.")
    args = parser.parse_args(argv)

    repo_dir = args.repo_dir.expanduser().resolve()
    home = args.home_dir.expanduser().resolve()
    reports_dir = repo_dir / "reports/weekly"
    config_path = repo_dir / LOCAL_CONFIG_NAME
    database = home / "Library/Application Support/DeskTodo/tasks.sqlite3"
    timezone = args.timezone or detect_timezone()

    issues = check_preflight(args.skip_build)
    if issues:
        for issue in issues:
            print("ERROR:", issue, file=sys.stderr)
        return 1

    if args.no_git:
        git_roots = []
    elif args.git_root:
        git_roots = [str(p.expanduser().resolve()) for p in args.git_root]
    else:
        git_roots = [str(repo_dir.parent)]

    git_authors = [a.strip() for a in args.git_author if a.strip()] or detect_git_authors()

    if args.agent == "auto":
        agents = detect_agents(home)
    elif args.agent == "both":
        agents = ["antigravity", "codex"]
    elif args.agent == "none":
        agents = []
    else:
        agents = [args.agent]

    if not args.dry_run:
        reports_dir.mkdir(parents=True, exist_ok=True)

    local_config = {
        "repoDir": str(repo_dir),
        "reportsDir": str(reports_dir),
        "database": str(database),
        "inbox": str(database.parent / "agent-inbox.json"),
        "gitRoots": git_roots,
        "gitAuthors": git_authors,
        "timezone": timezone,
        "cron": args.cron,
        "bootstrapHistoryScan": {
            "enabled": bool(args.scan_history),
            "days": max(1, args.history_days),
        },
    }
    write_text_file(config_path, json.dumps(local_config, ensure_ascii=False, indent=2) + "\n", args.dry_run)

    # Build ToDo.app
    if not args.skip_build:
        if args.dry_run:
            print(f"[dry-run] run {repo_dir}/Packaging/build-app.sh")
        else:
            print("▸ Building dist/ToDo.app ...")
            proc = subprocess.run(["bash", str(repo_dir / "Packaging/build-app.sh")], cwd=repo_dir, check=False)
            if proc.returncode != 0:
                print("ERROR: Packaging/build-app.sh failed.", file=sys.stderr)
                return proc.returncode
            if args.install:
                target = Path("/Applications/ToDo.app")
                print(f"▸ Installing to {target} ...")
                if target.exists():
                    shutil.rmtree(target)
                subprocess.run(["ditto", str(repo_dir / "dist/ToDo.app"), str(target)], check=True)

    created_artifacts = {
        "localConfig": str(config_path),
        "agentsConfigured": agents,
        "bootstrapHistoryScan": local_config["bootstrapHistoryScan"],
    }

    if "antigravity" in agents:
        sidecar_path = home / ".gemini/config/sidecars" / args.sidecar_id / "sidecar.json"
        sidecar_data = build_antigravity_sidecar(
            repo_dir, config_path, reports_dir, database, home, timezone, args.cron, args.display_name
        )
        write_text_file(sidecar_path, json.dumps(sidecar_data, ensure_ascii=False, indent=2) + "\n", args.dry_run)
        created_artifacts["antigravityAutomation"] = {
            "id": args.sidecar_id,
            "displayName": args.display_name,
            "path": str(sidecar_path),
            "schedule": f"CRON_TZ={timezone} {args.cron}",
        }

    if "codex" in agents:
        codex_prompt_path = reports_dir / ".codex-weekly-prompt.txt"
        write_text_file(codex_prompt_path, build_codex_prompt(repo_dir, config_path, reports_dir, timezone), args.dry_run)
        created_artifacts["codexPrompt"] = str(codex_prompt_path)

    if agents and not args.no_skill:
        skill_path = home / ".agents/skills/desk-todo-weekly-report/SKILL.md"
        write_text_file(skill_path, build_shared_skill(repo_dir, config_path, reports_dir), args.dry_run)
        created_artifacts["sharedSkill"] = str(skill_path)

    # Read-only smoke test of weekly_report.py context
    if not args.dry_run:
        smoke = subprocess.run(
            [sys.executable, str(repo_dir / "Scripts/weekly_report.py"), "context", "--config", str(config_path)],
            capture_output=True, text=True, check=False,
        )
        if smoke.returncode == 0:
            summary = json.loads(smoke.stdout)
            created_artifacts["smokeCheck"] = {
                "ok": True,
                "weekStart": summary.get("weekStart"),
                "todoAvailable": summary.get("todoAvailable"),
                "scannedRepos": summary.get("gitActivity", {}).get("scannedRepoCount", 0),
            }
        else:
            created_artifacts["smokeCheck"] = {"ok": False, "error": smoke.stderr.strip()}

    print(json.dumps(created_artifacts, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
