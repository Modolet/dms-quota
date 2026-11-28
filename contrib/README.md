# 本机 Antigravity 配额定时查询

这个可选的 NixOS 用户级 timer 在启用后检查一次，此后每次服务退出约 90–180 秒后再检查。附加的随机延迟用于分散请求。只有 Antigravity 配额缓存缺失或过期，并且当前用户有活动的 Antigravity 会话时，服务才会调用官方 `agy -p /usage`。

活动会话包括连接终端输入的交互式 `agy` 和 Antigravity GUI 主进程。后台 helper、单次 `agy -p` 查询和 Electron 子进程均不会触发刷新。

服务通过已安装的 Quota Monitor 插件写入 `${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/antigravity.json`。缓存通常有效 15 分钟，任何已记录的配额桶到达重置时间也会使缓存过期。刷新后以返回的新配额桶为准。跳过时只做本地检查，配额缓存及其更新时间保持原样。

查询失败时保留上次配额，从约 5 分钟开始随机退避，连续失败时最多退避 30 分钟。成功后清除退避。查询期间 `statusLine` 提交的新数据优先。

服务从用户服务的 `PATH` 查找 `agy`，当前支持已验证的 `1.5.13`。`/usage` 由 CLI 直接处理，不启动模型请求、不消耗额度，也不创建会话。 [Google Antigravity Headless mode 文档](https://antigravity.google/docs/cli/headless/)

## 安装与实测

在仓库根目录运行以下命令，先安装并单次验收。

```bash
install -Dm644 contrib/agy-usage.py "$HOME/.local/libexec/dms-quota/agy-usage.py"
install -Dm644 contrib/dms-quota-agy-usage.service "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dms-quota-agy-usage.service"
install -Dm644 contrib/dms-quota-agy-usage.timer "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/dms-quota-agy-usage.timer"
systemctl --user daemon-reload
systemctl --user start dms-quota-agy-usage.service
journalctl --user -u dms-quota-agy-usage.service -n 10
cat "${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/antigravity.json"
```

验收时打开 Antigravity GUI 或交互式 `agy`。等到配额缓存过期后手动启动一次服务，确认缓存的 `updatedAt` 更新并且 DMS 面板显示新额度。

```bash
systemctl --user enable --now dms-quota-agy-usage.timer
systemctl --user list-timers dms-quota-agy-usage.timer
```

通过 `systemctl --user disable --now dms-quota-agy-usage.timer` 停用定时查询。
