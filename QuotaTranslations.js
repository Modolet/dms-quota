.pragma library

var ZH_CN = {
    // Plugin & popout header
    "Quota Monitor": "额度监控",
    "Quota Monitor Settings": "额度监控设置",
    "Configure how Codex, Claude, and Antigravity subscription quotas appear in the bar. The popout always displays all detected services and windows.": "配置 Codex、Claude 与 Antigravity 订阅额度在状态栏中的显示方式。展开面板始终完整显示所有已检测到的服务与额度窗口。",
    "Refresh quota": "刷新额度",
    "Checking subscription usage...": "正在检查订阅额度…",
    "Checked %1 (%2)": "检查于 %1（%2）",
    "Unable to load quota data": "无法加载额度数据",
    "Subscription rate limits": "订阅额度限制",
    "Loading subscription quota...": "正在加载订阅额度…",
    "Failed to refresh quota": "刷新额度失败",
    "No quota services detected": "未检测到额度服务",
    "Sign in to Codex, or enable status line reporting in Claude Code or Antigravity, then refresh.": "请先登录 Codex，或在 Claude Code / Antigravity 中启用状态栏上报，然后刷新。",
    "No bar windows selected": "未选择状态栏窗口",
    "Custom bar mode is active with no windows checked. Select one or more windows in plugin settings to show them in the bar.": "当前处于自定义窗口模式且未勾选任何窗口。请在插件设置中勾选至少一个窗口以在状态栏显示。",

    // Bar compact status tokens
    "Err": "错误",
    "None": "未选",

    // Service status labels
    "OK": "正常",
    "Stale": "待更新",
    "Last recorded": "上次记录",
    "Not running": "未运行",
    "Unavailable": "不可用",
    "Waiting": "等待中",
    "No data": "暂无数据",
    "Live": "实时",
    "New": "新发现",
    "Preset": "预设",
    "Custom": "自定义",

    // Remaining / Used labels
    "%1 left": "剩余 %1",
    "%1 used": "已用 %1",
    "(%1 used)": "（已用 %1）",

    // Time & reset formatting
    "Resetting soon": "即将重置",
    "<1m": "不足 1 分钟",
    "Tomorrow %1": "明天 %1",
    "Reset time unavailable": "重置时间暂不可用",
    "Resetting soon (%1)": "即将重置（%1）",
    "Resets in %1 (%2)": "%1 后重置（%2）",
    "just now": "刚刚",
    "%1m ago": "%1 分钟前",
    "%1h ago": "%1 小时前",
    "%1d ago": "%1 天前",
    "Not updated yet": "尚未更新",
    "Updated %1 (%2)": "更新于 %1（%2）",
    "%1d %2h": "%1 天 %2 小时",
    "%1d": "%1 天",
    "%1h %2m": "%1 小时 %2 分",
    "%1h": "%1 小时",
    "%1m": "%1 分钟",

    // Window & model group labels
    "Quota": "额度",
    "Quota window": "额度窗口",
    "5-hour window": "5 小时窗口",
    "Weekly window": "每周窗口",
    "24-hour window": "24 小时窗口",
    "1-hour window": "1 小时窗口",
    "%1-day window": "%1 天窗口",
    "%1-hour window": "%1 小时窗口",
    "%1-minute window": "%1 分钟窗口",
    "Subscription": "订阅额度",
    "Gemini": "Gemini 模型",
    "Third-Party (3P)": "第三方模型 (3P)",
    "Other Buckets": "其他额度桶",
    "Gemini 5-hour": "Gemini 5 小时",
    "Gemini Weekly": "Gemini 每周",
    "3P 5-hour": "第三方 5 小时",
    "3P Weekly": "第三方每周",

    // Antigravity CLI scope & detected accounts
    "CLI Quota": "CLI 额度",
    "Current agy CLI": "当前 agy CLI",
    "Quota windows reflect the active agy CLI account.": "额度窗口仅反映当前 agy CLI 登录账号。",
    "Detected accounts (%1)": "已识别账号（%1）",
    "Antigravity Hub (recent sign-in)": "Antigravity Hub（最近登录）",
    "Antigravity account": "Antigravity 账号",
    "Antigravity (Legacy)": "Antigravity（旧配置）",

    // Settings labels & descriptions
    "Language": "显示语言",
    "Follow DMS / system language by default, or manually switch between Simplified Chinese and English.": "默认跟随 DMS / 系统语言，也可手动切换简体中文或英文。",
    "Follow DMS / System": "跟随 DMS / 系统",
    "Simplified Chinese": "简体中文",
    "English": "English",

    "Bar Display Mode": "状态栏显示模式",
    "Choose whether to auto-pick a service, pin a single service, show all services, or pick specific windows across services.": "选择自动切换服务、固定单个服务、显示全部服务，或跨服务自由勾选具体窗口。",
    "Auto (most urgent active)": "自动（优先显示最紧张的活跃服务）",
    "Custom windows (mix & match)": "自定义窗口（跨服务自由混搭）",
    "All services": "全部已检测服务",
    "Codex only": "仅 Codex",
    "Claude only": "仅 Claude",
    "Antigravity only": "仅 Antigravity",

    "Bar Windows": "状态栏显示窗口",
    "Check any combination of windows across services. Every checked window is shown in the bar with no cap; unchecked or missing data will never silently fall back to another item.": "可跨服务任意勾选要展示的额度窗口。所有勾选项均会在状态栏完整展示且不截断；未勾选或暂无数据时不会偷偷切换为其他项。",
    "Scan": "扫描额度桶",
    "Scanning...": "扫描中…",
    "Select detected": "勾选已检测项",
    "Clear": "清空",
    "Selected order (%1)": "已选窗口顺序（%1）",
    "No windows selected yet. Check one or more windows below; the bar will stay empty until you pick at least one.": "尚未勾选任何窗口。请在下方勾选至少一项；勾选前状态栏不会自动回退到其他服务。",
    "Move up": "上移",
    "Move down": "下移",
    "Remove": "移除",
    "Discovered %1 live window(s)": "已扫描到 %1 个实时额度窗口",
    "Scan failed: %1": "扫描失败：%1",
    "Missing in latest scan": "最近一次扫描未返回",
    "Unrecognized service": "未知服务",

    "Bar Window Order": "状态栏窗口排序",
    "Control how windows are ordered in the status bar.": "控制状态栏中多个额度窗口的排列顺序。",
    "Selection / default order": "按勾选顺序 / 默认顺序",
    "Lowest remaining first": "按剩余额度从低到高",
    "Shortest window first": "按窗口周期从短到长",

    "Indicator Style": "进度样式",
    "Display remaining quota in the status bar as progress bars or circular ring gauges.": "在状态栏中以条形进度条或圆环仪表盘显示剩余额度。",
    "Bar": "条形",
    "Ring": "圆环",

    "Compact Layout": "紧凑布局",
    "Reduce spacing, logo size, label width, and indicator width to save horizontal space in the status bar.": "收紧间距、Logo 尺寸、标签与进度条宽度，显著减少状态栏横向占用空间。",

    "Show Text Labels": "显示文字信息",
    "Show remaining percentage (and optional window names) alongside indicators in the bar.": "在状态栏进度指示旁显示剩余百分比（以及可选的窗口名称）。",

    "Show Window Names in Bar": "状态栏显示窗口名称",
    "Display window or model-group names (e.g. 5h, 7d, Gem 7d, 3P 5h) next to percentages. Turn off for a slimmer bar.": "在百分比旁显示窗口或模型组名称（如 5h、7d、Gem 7d、3P 5h）；关闭后状态栏更简洁。",

    "Refresh Interval": "自动刷新间隔",
    "How often to poll quota.py automatically. Right-click the bar widget or use the popout button to refresh immediately.": "自动轮询 quota.py 的时间间隔。右键状态栏组件或点击弹窗刷新按钮可立即刷新。",
    "s": "秒",

    "Antigravity Background Refresh": "Antigravity 后台按需刷新",
    "While Antigravity CLI, Hub, IDE, ACP or T3 Code is active, check the cache every 90–180 seconds and refresh expired usage via the official agy CLI (including T3 Code accounts).": "Antigravity CLI、Hub、IDE、ACP 或 T3 Code 运行时，每 90–180 秒检查一次缓存，并通过官方 agy CLI 按需刷新过期额度（支持 T3 Code 多账号）。",

    // Backend & frontend error/status messages
    "Sign in to Codex to see subscription usage.": "请登录 Codex 以查看订阅额度。",
    "API key sessions have no subscription quota.": "API Key 会话没有订阅额度。",
    "Codex quota request timed out.": "Codex 额度请求超时。",
    "Codex quota is unavailable.": "Codex 额度暂不可用。",
    "Codex returned no subscription quota windows.": "Codex 未返回订阅额度窗口。",
    "Subscription usage": "订阅额度使用情况",
    "Quota cache unavailable.": "额度缓存不可用。",
    "Waiting for updated %1 usage.": "等待更新 %1 额度数据。",
    "Waiting for subscription usage from %1.": "等待来自 %1 的订阅额度数据。",
    "%1 quota source not detected.": "未检测到 %1 额度来源。",
    "Updating %1...": "正在更新 %1…",
    "Failed to initialize quota fetch process.": "无法启动额度采集进程。",
    "Quota script timed out after 15s.": "额度脚本执行超过 15 秒超时。",
    "quota.py failed (exit %1): %2": "quota.py 执行失败（退出码 %1）：%2",
    "quota.py exited with code %1.": "quota.py 异常退出（退出码 %1）。",
    "Empty output from quota.py": "quota.py 未返回任何输出。",
    "Invalid JSON payload from quota.py": "quota.py 返回的 JSON 格式无效。"
};

// Context-disambiguated entries where the same English string has different Chinese meanings
var ZH_CN_CONTEXT = {
    "indicatorStyle": {
        "Bar": "条形",
        "Ring": "圆环"
    },
    "popoutBadge": {
        "Bar": "状态栏"
    }
};

function formatArgs(template, args) {
    var out = String(template === undefined || template === null ? "" : template);
    if (!args || args.length === 0)
        return out;
    for (var i = 0; i < args.length; i++) {
        var token = "%" + (i + 1);
        var val = args[i] === undefined || args[i] === null ? "" : String(args[i]);
        out = out.split(token).join(val);
    }
    return out;
}

function isZhLocale(locale) {
    if (!locale)
        return false;
    return String(locale).toLowerCase().indexOf("zh") === 0;
}

function lookup(term, locale, context) {
    if (!isZhLocale(locale))
        return term;
    if (context && ZH_CN_CONTEXT[context] && ZH_CN_CONTEXT[context][term])
        return ZH_CN_CONTEXT[context][term];
    if (ZH_CN[term] !== undefined)
        return ZH_CN[term];
    return term;
}

function translate(term, locale, args, context) {
    var base = lookup(term, locale, context);
    return formatArgs(base, args);
}

function translateBackendMessage(rawMsg, locale) {
    var msg = typeof rawMsg === "string" ? rawMsg.trim() : "";
    if (!msg)
        return "";
    if (!isZhLocale(locale))
        return msg;
    if (ZH_CN[msg] !== undefined)
        return ZH_CN[msg];

    var m = /^Waiting for updated (.+) usage\.$/.exec(msg);
    if (m)
        return translate("Waiting for updated %1 usage.", locale, [m[1]]);

    m = /^Waiting for subscription usage from (.+)\.$/.exec(msg);
    if (m)
        return translate("Waiting for subscription usage from %1.", locale, [m[1]]);

    m = /^(.+) quota source not detected\.$/.exec(msg);
    if (m)
        return translate("%1 quota source not detected.", locale, [m[1]]);

    m = /^Updating (.+?)\.?\.?\.?$/.exec(msg);
    if (m)
        return translate("Updating %1...", locale, [m[1]]);

    m = /^quota\.py failed \(exit (-?\d+)\): (.+)$/.exec(msg);
    if (m)
        return translate("quota.py failed (exit %1): %2", locale, [m[1], m[2]]);

    m = /^quota\.py exited with code (-?\d+)\.$/.exec(msg);
    if (m)
        return translate("quota.py exited with code %1.", locale, [m[1]]);

    return msg;
}
