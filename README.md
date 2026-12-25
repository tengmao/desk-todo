# ToDo (DeskTodo)

一个原生 macOS 桌面工作台待办便签，内置**待办清单、本机图文剪贴板、日历、iCloud 多端同步**，以及可与 **Antigravity / Codex** 联动的**每周自动复盘与重点任务回流**。

## 1 分钟上手（小白直接丢给 Antigravity 或 Codex）

不需要懂命令行——把仓库地址和下面任意一句话直接发给你的 **Antigravity** 或 **Codex**，它会自动完成编译、安装与每周一 08:00 自动周报配置（完整 Agent 执行手册见 [docs/AGENT_SETUP.md](docs/AGENT_SETUP.md)）：

- **发给 Antigravity**：
  > 帮我克隆 `https://github.com/tengmao/desk-todo`，阅读里面的 `docs/AGENT_SETUP.md`，按指引帮我编译安装 `ToDo.app`，配好与 Antigravity 联动的每周自动周报（我的代码项目在 `~/work`），并问我要不要顺便扫一下最近 14 天的历史工作对话自动生成初始待办。
- **发给 Codex**：
  > 帮我克隆 `https://github.com/tengmao/desk-todo`，阅读里面的 `docs/AGENT_SETUP.md`，帮我编译安装 `ToDo.app`，配好与 Codex 联动的每周自动周报（我的代码项目在 `~/work`），并问我要不要顺便扫一下最近 14 天的历史工作对话自动生成初始待办。

### 命令行一键初始化（可选）

需要 macOS 13+ 与 Xcode Command Line Tools（Swift 6+、Python 3.9+）：

```bash
git clone https://github.com/tengmao/desk-todo.git && cd desk-todo
./setup.sh --git-root ~/work --agent auto --install
open /Applications/ToDo.app
```

- `--agent` 支持 `auto`（自动检测本机 Antigravity / Codex）、`antigravity`、`codex`、`both`、`none`。
- 想在初始化时记录“扫描历史对话自动生成初始待办”偏好可加 `--scan-history --history-days 14`。
- 仅编译不装到 `/Applications` 时去掉 `--install`，直接双击 `dist/ToDo.app` 打开。

## 核心功能

- 在顶部输入任务，按回车添加。拖动待办右侧的手柄调整顺序，点任务右侧的复制图标可一键复制任务标题与备注（方便发给 Agent 继续修改），点铅笔编辑标题/备注/重复规则（每天/每周/每月），右键可复制、上移、下移。
- 新增时点输入框里的日历，或在编辑任务时设置、修改和清除到期时间。
- 待办分成「已逾期 / 今天 / 未来七天 / 更晚 / 未定日期」，空分组自动隐藏。有到期时间的任务按时间从早到晚排列；相同到期时刻和未定日期的任务各自可拖动排序。「未来七天」指明日起七个本地自然日，超过具体到期时刻即标红。
- 在「批量导入」粘贴多行文本，每行一条。Markdown 的 `- [x]` 项会直接进入「已完成」，时间按导入时刻记录。
- 「批量导入 → 智能解析」可从会议纪要或长文本提取待办和到期时间。导入前可改标题、调整日期或移除条目。本机提取支持复制出的 Action Plan 表格，包括任务、负责人和到期日期。可按负责人筛选。只写日期时按当天 23:59。
- 勾选后，任务会移到下方「已完成」。再次点击恢复待办，按到期时间重新排列，并保留完成历史。
- 右键「移入回收站」可删除任务。顶部垃圾桶进入回收站，可恢复或确认后彻底删除。恢复保留任务原来的创建时间、到期时间、完成状态和完成历史。
- 回收站保留 30 × 24 小时，到期后在应用打开时自动清理；开启文件夹同步时，读取并合并同步数据后再清理，同步文件读取失败时会暂缓清理。回收站中的任务暂不计入日历和汇总。彻底删除不可恢复。
- 顶部铃铛进入「到期提醒」设置，可选择逐项提醒或每日一次汇总，首次开启需要允许 macOS 通知。
- 点右上角的「置顶」切换浮动窗口。「显示时间」控制清单里的创建和完成时间。
- 顶部菜单栏显示待办数及快速勾选列表，全局快捷键 `⌃⌥T` 可随时唤起或隐藏窗口。
- 在「剪贴板」查看自动记录的本机复制历史（支持文本与图片、来源应用、搜索、置顶、一键复制、一键转为待办、随时暂停与清空）。自动跳过密码管理器标记的敏感/临时剪贴板，数据仅保存在本机 `~/Library/Application Support/DeskTodo/clipboard.sqlite3`，不参与 iCloud 同步或周报。
- 在「日历」选一天查看新建和完成的任务。有记录的日期带圆点。
- 在「汇总」切换每周或每月。周一为每周第一天，同一任务在一个统计周期内完成多次时计一次，显示该周期最后一次完成的时间。

任务数据保存在 `~/Library/Application Support/DeskTodo/tasks.sqlite3`。所有时间按 Mac 当前时区显示。

## 到期提醒

提醒默认关闭，在此 Mac 上单独开启。逐项提醒可选择前一天上午 9 点、任务到期时，或同时开启两者；只写日期的任务到期时刻为 23:59，可在任务编辑页调整。当天新增、改期的任务，只要到期时刻还未过去，仍会安排到期提醒。完成、删除、清除到期时间或改期后，应用会更新对应通知。

每日汇总模式在上午 9 点提醒一次，包含逾期、今天和明天到期的任务。只预先安排下一次汇总，应用运行时会续排。应用退出后，macOS 仍可投递已安排的通知；汇总内容以最后一次打开应用时的数据为准。其他 Mac 的修改需要本机应用打开并同步后才能更新通知。系统「专注模式」和通知权限可能影响实际展示。

逐项提醒最多预先安排最近 60 条，应用运行时会继续补充。通知权限被拒绝时，可从提醒设置打开系统通知设置。

## 工作周报（Antigravity / Codex + 本机 Git + ToDo）

「汇总 → 每周」默认打开最近结束的一周，显示结合本机 Git 提交、Antigravity / Codex 工作对话与 ToDo 数据的文字周报：顶部突出展示「本周工作重点建议（`weeklyFocus`）」，并在打开或刷新到最新一期周报时自动去重加入 ToDo 待办（附带详情备注）；下方按项目分组列出本周完成、进行中和下周计划，并保留来源（支持 `conversation://`、`codex://`、`git://`、`https://`）和覆盖范围。支持自定义周报文件夹（可放入 iCloud Drive 供多台 Mac 共享）、复制全文、打开周报文件夹。

定时自动化设为每周一 08:00（本地时区），生成刚结束的上一自然周周报，严格只读采集，不修改任务状态或业务仓库。维护入口：
- `./setup.sh --git-root ~/work --agent auto` 一键生成本机配置 `.desk-todo-local.json` 并配置 Antigravity / Codex 联动；
- `python3 Scripts/weekly_report.py context --config .desk-todo-local.json` 只读导出本周 ToDo 上下文（含任务备注/重复规则）与本机 Git 提交；
- `python3 Scripts/weekly_report.py publish --input /path/to/report.json --config .desk-todo-local.json` 验证报告并原子写入，校验失败保留原有周报；
- `python3 Scripts/weekly_report.py enqueue-todos --input /path/to/todos.json --config .desk-todo-local.json` 安全向 `ToDo.app` 投递初始或建议待办（通过 `agent-inbox.json` 原子队列，应用启动或 15 秒内自动去重导入并支持 4 秒撤销，不直接写入 `tasks.sqlite3`）。

## 从源码构建

需要 macOS 13+ 和 Swift 6 或更高版本。运行 `./Packaging/build-app.sh` 生成当前架构的 `dist/ToDo.app`（可通过 `DESK_TODO_SIGN_IDENTITY` 指定固定签名证书）。运行 `swift test --disable-xctest` 和 `python3 -m unittest discover -s Tests/WeeklyReportScriptTests` 执行全量测试。

## 多台 Mac 同步

在每台 Mac 上打开 iCloud Drive，并登录同一个 Apple 账户。在第一台 Mac 的 iCloud Drive 里创建一个专用文件夹，例如「ToDo 同步」。在每台 Mac 的 ToDo 顶部点击云朵，选择同一个文件夹。

新增、改名、到期时间、完成、恢复待办、排序、移入回收站、恢复任务和彻底删除都会参与同步。各台 Mac 仍然使用自己的本地 SQLite 文件，断网时可以继续编辑。ToDo 打开时会每 15 秒检查同步文件，也可以点「立即同步」。文件在设备之间的传输由 iCloud Drive 完成。

同时修改同一任务的不同字段时，应用会合并改动。同一字段的并发改动按同步版本裁决。离线改名或完成不会把回收站任务恢复；彻底删除优先，避免旧副本复活。关闭同步后，应用停止交换文件，设备上的任务可以继续使用。

自动过期清理与手动彻底删除不同：其他 Mac 已对同一条回收站任务执行恢复、但恢复数据较晚才同步过来时，仍可恢复该设备保留的任务记录。手动彻底删除则不会被远端恢复覆盖。

回收站版本使用同步格式 v2，并兼容读取旧格式 v1。使用多台 Mac 时请全部更新到此版本；旧版遇到新同步文件会停止同步，避免错误处理回收站。

## 可选模型接口

在「批量导入 → 智能解析 → 模型配置」填写任意 OpenAI 兼容 HTTPS 接口地址、模型名和 API 密钥。保存的密钥留在此 Mac 的钥匙串。

也可以用 `OPENAI_BASE_URL`、`OPENAI_API_KEY` 和 `MODEL_NAME` 环境变量启动应用。环境变量的密钥只用于同一个接口地址。点「本机提取」时原文留在本机。点「用模型解析」时，粘贴的原文才会发送到所配置的模型接口。
