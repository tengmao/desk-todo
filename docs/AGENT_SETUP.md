# DeskTodo AI Agent 一键初始化指南（Antigravity / Codex 通用）

这份文档专门写给 **Antigravity**、**Codex**（或其他支持终端的 AI 编程助手）。当用户把本仓库地址丢给你并要求“帮我安装并配好周报联动”时，请严格按以下步骤执行。

---

## 第 1 步：确认三个个性化选项（如用户未说明）

如果用户在首条消息里已经明确给出了全部信息，直接跳到第 2 步；否则只用一句话一次问清：
1. 你的代码项目主要放在哪个目录？（例如 `~/work`、`~/Projects`，用于每周周报自动扫描 Git 提交；如不需要扫 Git 可填“不扫”）
2. 是否需要把构建好的 `ToDo.app` 直接安装到 `/Applications`？（默认在项目 `dist/ToDo.app`）
3. 初始化完成后，**是否需要扫描你最近 14 天的 Antigravity / Codex 历史工作对话，自动提取未闭环事项生成初始 ToDo**？（默认不扫描；也可以指定天数，如最近 7 天或 30 天）

---

## 第 2 步：运行一键初始化脚本

在仓库根目录执行（脚本幂等、零第三方依赖，仅使用 macOS 自带 Swift 与 Python 3）：

```bash
chmod +x setup.sh Packaging/build-app.sh
./setup.sh --git-root <用户的代码目录> --agent <antigravity|codex|both> [--install] [--scan-history --history-days 14]
```

参数说明：
- `--agent auto`（默认）：自动检测本机已安装的 Antigravity（`~/.gemini/config`）或 Codex（`~/.codex`）；也可显式指定 `antigravity`、`codex` 或 `both`。
- `--no-git`：如果用户不想扫描本地 Git 仓库，可替换 `--git-root`。
- `--git-author <邮箱或名字>`：可选，不传时自动读取用户 `git config --global user.email / user.name`。
- `--timezone Asia/Shanghai`：可选，不传时自动探测本机时区。
- `--cron "0 8 * * 1"`：可选，默认每周一 08:00。
- `--scan-history` / `--history-days <天数>`：可选，记录用户希望在初始化后扫描最近 N 天（默认 14 天）历史对话自动生成初始 ToDo。

脚本会自动完成以下全部工作：
1. 环境预检（macOS 13+、Swift、Python 3、Git）；
2. 生成本机私有的 `.desk-todo-local.json`（已被 `.gitignore` 忽略，记录仓库路径、周报目录、Git 根目录、作者与时区）；
3. 编译并签名 `dist/ToDo.app`（带 `--install` 时同步安装到 `/Applications/ToDo.app`）；
4. **Antigravity 联动**：自动生成每周一 08:00 定时自动化配置（`DeskTodo Weekly Report`），附带经校验的最小只读/发布权限，并安装共享技能 `~/.agents/skills/desk-todo-weekly-report/SKILL.md`；
5. **Codex 联动**：生成定制化的周报自动化 Prompt（`reports/weekly/.codex-weekly-prompt.txt`，已忽略入库），并安装共享技能 `~/.agents/skills/desk-todo-weekly-report/SKILL.md`；
6. 执行一次只读 `weekly_report.py context --config .desk-todo-local.json` 冒烟自检并输出 JSON 汇总。

---

## 第 3 步：完成对应平台的最后一步激活

### 如果你是 Antigravity
1. **切勿自己修改 `config.json` 强制开启自动化**。
2. 告知用户 **`DeskTodo Weekly Report`** 定时任务已创建好（每周一 08:00），并给出按钮引导用户在自动化面板中一键开启：`[Open Automations Dashboard](sidecar://dashboard)`。
3. 询问用户是否现在立即试跑生成一份“本周至今”的周报，验证周报展示与「本周工作重点建议」自动同步进 ToDo。

### 如果你是 Codex
1. 读取刚才生成的 `reports/weekly/.codex-weekly-prompt.txt`。
2. 引导用户在 Codex 的定时任务 / Automations 中新建每周一 08:00 任务并粘贴该 Prompt（或由 Codex 直接创建对应的定时工作流）。
3. 询问用户是否立即按该 Prompt 试跑一次生成本周周报，确认 `ToDo → 汇总 → 每周` 正常显示。

---

## 第 4 步（可选）：扫描历史对话自动生成初始 ToDo

**仅当用户在第 1 步明确选择“扫描历史对话生成初始 ToDo”时执行**；如果用户选择跳过，直接进入第 5 步。

1. **采集最近 N 天（默认 14 天）的工作对话**：
   - **Antigravity**：通过 `ConversationService/ListConversations` 列出最近对话，筛选工作相关对话并读取 `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`（来源记为 `conversation://<UUID>`）。
   - **Codex**：通过 `list_projects` / `list_threads` / `read_thread` 查阅最近工作线程（来源记为 `codex://threads/<UUID>`）。
   - **过滤原则**：排除闲聊/私人对话、已经明确完成关闭的事项、以及任何密码/密钥/Token/内部敏感凭据。
2. **提炼高价值未闭环待办（建议 3–12 条，去重合并）**：
   每条输出 JSON 对象，包含：
   - `project`（可选）：项目名，导入后会自动格式化为 `[项目名] 标题`；
   - `title`（必填）：简洁明确的动作标题；
   - `notes`（可选）：上下文摘要、文件/分支/待确认点，方便用户在 ToDo 中一键复制发回 Agent 继续改；
   - `dueAt`（可选）：若对话中有明确截止时间，填写带时区的 ISO 8601 时间（如 `2026-12-28T18:00:00+08:00`）；
   - `source`（可选）：合法的 `conversation://<UUID>`、`codex://threads/<UUID>`、`git://<repo>/<sha>` 或无凭据 `https://` 链接。
3. **通过安全投递队列导入（严禁直接写 `tasks.sqlite3`）**：
   先向用户列出将要导入的清单摘要（如果用户要求“直接帮我导进去”可直接执行），将 JSON 写入 `/tmp/desk-todo-initial.json` 后运行：
   ```bash
   python3 Scripts/weekly_report.py enqueue-todos \
     --input /tmp/desk-todo-initial.json \
     --config .desk-todo-local.json
   ```
   - 该命令会校验字段并原子写入 `~/Library/Application Support/DeskTodo/agent-inbox.json`；
   - `ToDo.app` 启动时（或运行中每 15 秒）会自动读取并去重写入本地 SQLite、触发 iCloud 同步（若已开启）、清空收件箱，并在底部弹出 **4 秒撤销条** 方便误导时一键撤回。

---

## 第 5 步：启动应用并做首次体验引导

打开应用：
```bash
open dist/ToDo.app   # 如加了 --install 则运行 open /Applications/ToDo.app
```

向用户简短提示 3 个开箱能力（无需逐个强制配置）：
- **快捷键与菜单栏**：顶部菜单栏常驻待办计数与最近剪贴板，全局快捷键 `⌃⌥T` 随时唤起或隐藏窗口；
- **多台 Mac 同步（可选）**：点顶部云朵图标，在每台 Mac 上选择 iCloud Drive 里的同一个文件夹即可；
- **周报与 Agent 闭环**：每周复盘顶部的「本周工作重点建议」会自动去重加入待办并附带详情备注；点任意任务右侧的复制图标，可直接复制「标题 + 备注」发给 Antigravity 或 Codex 继续干活。
