# 本机 Antigravity 配额定时查询

这个可选的 NixOS 用户级 timer 使用已登录的 Antigravity CLI，每 60 分钟运行一次配额检查。服务从用户服务的 `PATH` 查找 `agy`，仅接受已验证的 `1.5.13`。官方 `agy -p /usage` 由 CLI 直接处理，不启动模型请求、不消耗额度，也不创建会话。 [Google Antigravity Headless mode 文档](https://antigravity.google/docs/cli/headless/)

服务使用已安装的 Quota Monitor 插件更新 DMS 读取的 `${XDG_CACHE_HOME:-$HOME/.cache}/dms-quota/antigravity.json`。缓存 15 分钟内有效时跳过查询。查询失败或查询期间已有新的 `statusLine` 更新时保留现有缓存。下一次尝试由 timer 调度。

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

缓存仍有效时服务会直接退出。验收时可等缓存进入陈旧状态，再手动启动一次服务，确认缓存的 `updatedAt` 更新并且 DMS 面板显示新额度。

```bash
systemctl --user enable --now dms-quota-agy-usage.timer
systemctl --user list-timers dms-quota-agy-usage.timer
```

通过 `systemctl --user disable --now dms-quota-agy-usage.timer` 停用定时查询。
