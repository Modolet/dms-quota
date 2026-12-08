# QuotaMonitor (`quotaMonitor`)

面向 [DankMaterialShell (DMS)](https://duxlabs.dev/docs/dankmaterialshell/plugins) 的状态栏订阅额度监控插件，用于在 DankBar 上显示本地已登录 AI 工具（Codex、Claude Code、Antigravity）的订阅剩余额度（如 **5 小时（5h）**、**每周（7d / Weekly）** 及按比例显示的额度桶），并在展开面板中查看各服务明细与重置时间。

- **插件 ID**：`quotaMonitor`
- **环境依赖**：仅需系统自带 `python3`（纯标准库，无需额外 pip 依赖）
- **隐私与合规**：仅通过官方机制读取额度，**不读取登录令牌/密钥文件，也不会主动发起模型请求**（Antigravity 主动按需刷新默认开启，可在插件设置中关闭）

---

## Nix / Home Manager

在宿主 flake 中添加输入：

```nix
inputs.dms-quota = {
  url = "github:Modolet/dms-quota";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

在已导入 DMS 模块、能访问 `inputs` 和 `pkgs` 的 Home Manager 配置中加入：

```nix
programs.dank-material-shell.plugins.quotaMonitor.src =
  inputs.dms-quota.packages.${pkgs.stdenv.hostPlatform.system}.default;
```

应用配置后，在 DMS 启用 **Quota Monitor** 并添加到 DankBar。支持 `x86_64-linux` 和 `aarch64-linux`，可用 `nix build github:Modolet/dms-quota` 单独构建。Nix 包自带 Python 运行时；下文状态行示例中的 `python3 "…/QuotaMonitor/quota.py"` 可替换为 `"${XDG_CONFIG_HOME:-$HOME/.config}/dms/plugins/quotaMonitor/bin/dms-quota"`，后面的参数保持相同。

## 手动安装与启用

1. 在项目根目录执行以下命令，安装插件、根目录 Python 运行时模块（排除 `test_*.py` 测试文件）、服务 Logo 和翻译资源：

   ```sh
   PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor"
   mkdir -p "$PLUGIN_DIR"
   cp plugin.json *.qml QuotaTranslations.js "$PLUGIN_DIR/"
   find . -maxdepth 1 -type f -name '*.py' ! -name 'test_*.py' -exec cp {} "$PLUGIN_DIR/" +
   cp -r logos translations "$PLUGIN_DIR/"
   ```

   > 说明：若仓库中新增了其他资源目录，请一并复制到 `$PLUGIN_DIR/`。若当前 DMS 版本使用 `${XDG_CONFIG_HOME:-$HOME/.config}/dms/plugins/`（且未与 `DankMaterialShell` 软链接互通），请同步复制到该目录下的 `QuotaMonitor/`。

2. 打开 DMS 设置：**Settings → Plugins → Scan for Plugins**，启用 **Quota Monitor**（插件 ID：`quotaMonitor`）。
3. 在 DankBar 小组件配置中添加 **Quota Monitor** 即可在状态栏显示。

---

## 数据来源与配置

### 1. Codex CLI（自动识别）

- **获取方式**：插件后台通过 `codex app-server --listen stdio://` 调用官方接口 `account/read`（不主动刷新 token）与 `account/rateLimits/read`。
- **使用条件**：`codex` 已加入 `PATH`，且已通过官方订阅账号登录（例如运行 `codex login`）。
- **限制**：使用 API Key 会话时无订阅额度数据。

### 2. Claude Code（通过官方 `statusLine` 接入）

Claude Code 通过官方 `statusLine` 钩子在会话期间把状态 JSON（含 `rate_limits`）通过 `stdin` 传给外部命令，本插件提供 `python3 quota.py claude-statusline` 来接收并缓存额度数字。

#### 方案 A：当前未配置 `statusLine`

在 `~/.claude/settings.json` 中加入以下配置即可（`quota.py claude-statusline` 本身会输出一行简洁的状态栏摘要，如 `Claude remaining: 5h 88% · 7d 95%`）：

```json
{
  "statusLine": {
    "type": "command",
    "command": "python3 \"${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor/quota.py\" claude-statusline"
  }
}
```

#### 方案 B：保留已有 `statusLine`（POSIX 包装脚本）

如果你已有自定义 `statusLine`，无需丢弃原配置，只需创建一个 POSIX `sh` 包装脚本把同一份 `stdin` JSON 同时传给 `quota.py` 与既有命令（既有命令通过参数传入）：

1. 创建 `~/.claude/statusline-wrapper.sh` 并赋予执行权限（`chmod +x ~/.claude/statusline-wrapper.sh`）：

   ```sh
   #!/bin/sh
   payload=$(cat)
   printf '%s\n' "$payload" | python3 "${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor/quota.py" claude-statusline >/dev/null 2>&1 || true
   if [ "$#" -gt 0 ]; then
     printf '%s\n' "$payload" | "$@"
   fi
   ```

2. 在 `~/.claude/settings.json` 中把原命令及参数接在包装脚本后：

   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "~/.claude/statusline-wrapper.sh ~/.claude/你的原statusline脚本.sh"
     }
   }
   ```

   > 若原 `statusLine.command` 包含管道、重定向或环境变量赋值等 shell 语法，可将其包在 `sh -c '...'` 中作为参数传入。

### 3. Antigravity CLI

正常使用消费者计划时，**推荐优先使用官方 `statusLine` 被动上报**：完全被动接收 CLI 会话传来的状态 JSON，关闭按需刷新后，插件后台不会启动 `agy` 进程，也不会主动发起任何查询。对于希望在 GUI 或未频繁刷新状态栏时自动补全缓存的用户，新版插件另行内置了默认开启的按需刷新开关，无需配置 systemd 或外部命令。

#### 方式一：官方 `statusLine` 被动接入（推荐，完全被动）

Antigravity CLI（`agy`）通过官方 `statusLine` 钩子在会话状态变化时把包含 `quota` 分组的 JSON 通过 `stdin` 传给外部命令。本插件提供 `python3 quota.py antigravity-statusline` 来接收并缓存其中**有剩余比例**的额度桶；仅使用此方式时，插件后台**不会启动 `agy` 进程，也不会直接访问 Antigravity 服务**。

##### 方案 A：当前未配置 `statusLine`

在 `agy` 交互会话中直接运行以下官方 `/statusline` 命令，即可自动写入 `~/.gemini/antigravity-cli/settings.json` 并立即生效（`quota.py antigravity-statusline` 会输出简洁的状态栏摘要，如 `Antigravity remaining: gemini-weekly 75%`）：

```text
/statusline python3 "${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor/quota.py" antigravity-statusline
```

也可以手动在 `~/.gemini/antigravity-cli/settings.json` 中加入以下配置（`statusLine` 必须为 camelCase 对象，不能设为布尔值；若希望同时保留内置状态栏，可添加 `"stack_with_default": true`）：

```json
{
  "statusLine": {
    "type": "command",
    "command": "python3 \"${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor/quota.py\" antigravity-statusline"
  }
}
```

> 提示：在 `agy` 中运行 `/statusline off` 可暂停自定义脚本并切回内置状态栏（对应 `statusLine.enabled: false`，配置会保留），运行 `/statusline delete` 则清除配置恢复默认。

##### 方案 B：保留已有 `statusLine` 命令（POSIX 包装脚本）

如果你已有自定义 `statusLine`，无需丢弃原配置，只需创建一个 POSIX `sh` 包装脚本把同一份 `stdin` JSON 先传给 `quota.py`（丢弃其输出以保持原状态栏外观），再转给既有命令：

1. 创建 `~/.gemini/antigravity-cli/statusline-wrapper.sh` 并赋予执行权限（`chmod +x ~/.gemini/antigravity-cli/statusline-wrapper.sh`）：

   ```sh
   #!/bin/sh
   payload=$(cat)
   printf '%s\n' "$payload" | python3 "${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins/QuotaMonitor/quota.py" antigravity-statusline >/dev/null 2>&1 || true
   if [ "$#" -gt 0 ]; then
     printf '%s\n' "$payload" | "$@"
   fi
   ```

2. 在 `agy` 会话中运行 `/statusline` 更新命令（将原命令及参数接在包装脚本后）：

   ```text
   /statusline ~/.gemini/antigravity-cli/statusline-wrapper.sh ~/.gemini/antigravity-cli/你的原statusline脚本.sh
   ```

   或手动修改 `~/.gemini/antigravity-cli/settings.json`：

   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "~/.gemini/antigravity-cli/statusline-wrapper.sh ~/.gemini/antigravity-cli/你的原statusline脚本.sh"
     }
   }
   ```

   > 若原 `statusLine.command` 包含管道、重定向或环境变量赋值等 shell 语法，可将其包在 `sh -c '...'` 中作为参数传入。

#### 方式二：新版内置按需刷新（默认开启）

新版已将 Antigravity 按需刷新直接内置于插件中——**无需配置 systemd service/timer，也无需安装外部脚本或执行额外命令**。

- **设置**：Antigravity 按需刷新默认开启，可在 **DMS 插件设置**中关闭。已保存的开关值继续生效。
- **前置条件**：本机已安装官方 Antigravity CLI（`agy`）且版本为 **`1.5.22+`**（调用官方 `agy usage --json`，同时兼容旧版 `1.5.13`），已完成账号登录，并确保 `agy` 在 DMS 插件运行环境的 `PATH`（或 `~/.gemini/bin/agy`）中可见。
- **适用范围**：支持以下全部模式，各账号独立缓存、独立节流与退避：
  - **T3 Code 多账号**：针对已在 T3 Code 中启用且已由 T3 Code 生成 `usage-home` 的 Antigravity 实例，直接使用对应 `usage-home` 并行调用 `agy usage --json`（插件仅核对非敏感邮箱字段，不读取或复制任何 OAuth 凭据）。
  - **独立 `agy` CLI 账号**：自动识别 `~/.gemini/antigravity-cli` 已登录邮箱并使用默认环境调用 `agy usage --json`；带邮箱的官方 `statusLine` 报告仍可随时更新对应账号缓存。
  - **无账号记录时的旧版单快照**：保持兼容，刷新 `antigravity.json`。
- **工作与节流机制**：
  - 开启后，插件每 **90–180 秒**随机触发一次本地检查（随机延迟用于分散检查时机），打开展开面板或手动刷新时也会按需触发检查。
  - 每次检查优先验证各账号对应的本地缓存（`${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/antigravity-*.json` 或 `antigravity.json`）：只有在**缓存缺失或已过期**（默认 **15 分钟**有效，或任一已记录额度桶到达重置时间），**且检测到当前用户存在对应活跃客户端进程**（交互式 `agy` 会话、Hub 或 IDE 主进程、`agy acp` 服务，以及对 T3 Code 账号生效的 `t3code` / `t3` 主进程；后台 helper、单次 `agy -p` 调用和 Electron 子进程均不会触发）时，才会调用官方 `agy usage --json`（旧版 `1.5.13` 回退为 `agy -p /usage`）更新对应账号缓存；其余情况仅做本地检查并跳过。
  - `agy usage --json` 由 CLI 直接查询额度，不启动模型对话请求、不消耗 token，也不创建会话；查询期间若官方 `statusLine` 提交了新数据，以 `statusLine` 为准；查询失败时保留上次配额，按账号各自从约 5 分钟起随机退避（连续失败最多退避约 30 分钟）。

> **重要合规与风险提示（Google Antigravity FAQ 消费者计划限制）**
>
> 根据 [Google Antigravity FAQ](https://antigravity.google/docs/faq) 及附加服务条款，**消费者计划（Free、Google AI Plus、Google AI Pro、Google AI Ultra）不支持将官方 `agy` 或其服务封装到第三方编码代理、编排器或外部应用中**，也不允许提取、复用个人 OAuth 凭据或自动化切换账号；在第三方软件或外部封装下借助消费者计划访问 Antigravity 违反服务条款，**可能导致账号被限流、停用或封禁**。若需要在第三方工具或外部集成中调用 Gemini 模型，官方建议使用 **Gemini Enterprise** 或 **Google AI Studio API Key（`GEMINI_API_KEY`）**。
>
> **请勿将本插件的低频节流视为“安全或免封号保证”**：本插件即便采用90–180 秒随机检查、15 分钟缓存、仅真实客户端活动触发及失败退避，也**绝不承诺、亦无法保证低频调用不会被平台风控或封号**。若对消费者计划条款有任何顾虑，请关闭此开关，仅使用上方的**官方 `statusLine` 完全被动模式**。

#### 从旧版 `contrib/` systemd timer 迁移停用

新版不再使用 `contrib/` 下的 systemd timer。如果你此前安装过旧版 `dms-quota-agy-usage.timer`，请先在终端执行一次停用命令：

```sh
systemctl --user disable --now dms-quota-agy-usage.timer
```

若此前还手动复制过旧版 unit 与辅助脚本，可一并清理：

```sh
systemctl --user disable --now dms-quota-agy-usage.timer && rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dms-quota-agy-usage.timer" "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dms-quota-agy-usage.service" "$HOME/.local/libexec/dms-quota/agy-usage.py" && systemctl --user daemon-reload
```

---

## 行为与限制说明

- **自动识别范围**：目前支持 **Codex**、**Claude Code** 与 **Antigravity**。当 `PATH` 中存在 `codex` 时自动检测 Codex；当 `PATH` 中存在 `claude` 或本地已有 `${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/claude.json` 缓存时显示 Claude Code；当 `PATH` 中存在 `agy`、本地已有 `${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/antigravity.json` 缓存或检测到账号记录时显示 Antigravity。未安装的工具会自动省略。
- **Gemini 多账号**：插件按邮箱合并 Antigravity Hub 最近登录记录、独立 `agy` CLI 登录账号和 T3 Code 已启用的 Antigravity 实例（保留实例自定义名称）。设置页为每个识别到的邮箱列出独立窗口，可同时勾选多个账号的 Gemini 5 小时、每周或第三方模型额度。缺少该账号的额度数据时，对应窗口显示“暂无数据”。
- **更新机制**：
  - 状态栏组件默认每 **60 秒**自动刷新一次，可在设置中调整为 30–300 秒，也可在展开面板中手动点击刷新。
  - **Codex**：由 `quota.py` 按需向本地 `codex app-server` 查询；正常结果缓存 60 秒，失败或不可用时退避 180 秒。
  - **Claude Code**：依赖会话期间触发 `statusLine` 被动更新缓存（插件后台**不启动 `claude` 进程，也不直接访问 Claude 服务**），按额度数值或重置时间最近一次变化计时。
  - **Antigravity**：支持官方 `statusLine` 被动更新缓存与内置按需刷新；开启按需刷新时，插件会在 90–180 秒随机检查（及手动刷新/展开面板）中确认对应账号缓存已满 15 分钟或桶已重置且客户端活跃后，调用官方 `agy usage --json`（旧版 `1.5.13` 回退 `-p /usage`）补全对应账号缓存。关闭按需刷新后，后台不会启动 `agy` 进程。
  - **Antigravity 未运行**：对应客户端（交互式 `agy`、Hub/IDE、`agy acp` 或对应 T3 Code 实例的 `t3code` 进程）未运行时，面板将对应 Antigravity 标为未运行，有缓存时仍显示符合过期规则的额度窗口和更新时间。
  - **陈旧与过期策略**：Claude Code 与 Antigravity 缓存 15 分钟内视为最新（`ok`），15–60 分钟标记为陈旧（`stale`），超过 60 分钟时，Antigravity 仍显示有明确重置时间的窗口上次报告的值，并标为待更新，直到窗口重置。其余旧数据停止展示。
- **剩余与重置**：
  - 状态栏与展开面板将上游已用比例统一换算为**剩余额度百分比**（`100% - 已用%`），分别标注 `5h` 与周（`7d` / Weekly）窗口，并显示各自的重置时间与最近更新时间。
  - **Antigravity 桶映射**：`quota.py` 仅读取 `quota` 分组中带有比例（`remaining_fraction` 为 `0`–`1` 数值且未设置 `disabled`）的桶，自动跳过仅有固定数值（如 `remaining_amount`）或已禁用的项；目前已在本机确认并映射 **`gemini-5h`**、**`3p-5h`**（5 小时窗口 / `300` 分钟）与 **`gemini-weekly`**、**`3p-weekly`**（周窗口 / `10080` 分钟 / `7d`），其余有比例的桶在状态栏命令输出与缓存记录中保留实际桶标签。
- **首次交互与无数据状态**：
  - 配置 Claude Code 或 Antigravity `statusLine` 后，**需要启动对应 CLI 并至少触发一次会话状态更新/响应**，才会收到首批额度数据。
  - 在首次交互前、窗口已重置且尚无新响应、未登录订阅账号或使用 API Key 时，插件会如实显示等待数据或不可用提示，不会估算或伪造额度。

---

## 显示与交互特性

可在 DMS 插件设置与状态栏组件中按需调整：

- **中英文界面**：支持中文与英文界面显示。
- **服务 Logo 区分**：使用各服务 Logo（来自 `logos/`）在状态栏与面板中直观区分 Codex、Claude 与 Antigravity。
- **紧凑模式切换**：支持切换紧凑显示模式，在状态栏空间有限时精简展示。
- **跨服务窗口勾选**：支持按具体跨服务窗口逐项勾选状态栏展示条目（例如同时勾选 `Codex 7d` + `gemini-weekly` + `gemini-5h` 组合显示），也可按服务来源筛选或默认优先显示当前剩余额度最低的服务。
- **显示风格与文字**：支持**条形**（Bar）与**圆环**（Ring）两种进度展示样式（适配横向与纵向 DankBar），并可开关状态栏百分比文字。
- **展开全部**：支持在展开面板中查看或展开全部已识别服务的完整窗口列表、剩余比例、重置时间、更新时间及状态提示。

---

## 官方文档参考

- [DankMaterialShell 插件文档](https://duxlabs.dev/docs/dankmaterialshell/plugins) / [插件概览](https://duxlabs.dev/docs/1.6/dankmaterialshell/plugins-overview)
- [Claude Code Status Line 文档](https://code.claude.com/docs/en/statusline)
- [Antigravity CLI Status Line 文档](https://antigravity.google/docs/cli/statusline) / [`/statusline` 命令文档](https://antigravity.google/docs/cli/commands/statusline) / [Headless 模式文档](https://antigravity.google/docs/cli/headless/) / [Antigravity FAQ](https://antigravity.google/docs/faq)
- [OpenAI Codex App Server 文档](https://developers.openai.com/codex/app-server/)（[GitHub: openai/codex](https://github.com/openai/codex)）
