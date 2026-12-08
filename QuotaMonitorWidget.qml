import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    QuotaLogic {
        id: logic
    }

    QuotaI18n {
        id: i18n
        pluginId: root.pluginId || "quotaMonitor"
        languageMode: root.languageMode
    }

    layerNamespacePlugin: "quota-monitor"
    popoutWidth: 396

    // Settings backed by PluginSettings / pluginData
    readonly property string languageMode: {
        const lang = pluginData?.languageMode;
        return (lang === "auto" || lang === "zh_CN" || lang === "en") ? lang : "auto";
    }
    readonly property string serviceMode: {
        const mode = pluginData?.serviceMode;
        return (mode === "auto" || mode === "custom" || mode === "all" || mode === "codex" || mode === "claude" || mode === "antigravity")
            ? mode
            : "auto";
    }
    readonly property var selectedWindows: logic.normalizeSelectedWindowIds(pluginData?.selectedWindows)
    readonly property string barSortMode: {
        const sort = pluginData?.barSortMode;
        return (sort === "selection" || sort === "lowest" || sort === "duration") ? sort : "selection";
    }
    readonly property string indicatorStyle: pluginData?.indicatorStyle === "ring" ? "ring" : "bar"
    readonly property bool compactLayout: pluginData?.compactLayout !== undefined ? Boolean(pluginData.compactLayout) : false
    readonly property bool showText: pluginData?.showText !== undefined ? Boolean(pluginData.showText) : true
    readonly property bool showWindowLabel: pluginData?.showWindowLabel !== undefined ? Boolean(pluginData.showWindowLabel) : true
    readonly property int refreshIntervalSec: {
        const n = Number(pluginData?.refreshInterval);
        return (Number.isFinite(n) && n >= 15 && n <= 3600) ? Math.round(n) : 60;
    }
    readonly property bool antigravityAutoRefresh: logic.normalizeAntigravityAutoRefresh(pluginData?.antigravityAutoRefresh)

    // Data & runtime state
    property var services: []
    property var knownServiceNames: ({})
    property bool hasLoaded: false
    property bool isRefreshing: false
    property bool isRefreshingAntigravity: false
    property string loadError: ""
    property double lastCheckedAt: 0
    property double nowSec: Math.floor(Date.now() / 1000)

    property var _activeProcess: null
    property var _antigravityProcess: null
    property double _lastAntigravityCheckAt: 0
    property bool _transientRetryScheduled: false
    property bool _componentReady: false
    property bool _destroyed: false

    // Unified bar groups:
    // - Custom mode: ALL checked windows in exact order (no truncation, no silent fallback when empty/missing)
    // - Legacy modes: auto / all / codex / claude / antigravity
    readonly property var barModel: logic.selectBarGroups(
        root.services,
        root.serviceMode,
        root.selectedWindows,
        root.barSortMode,
        root.knownServiceNames,
        i18n.effectiveLocale
    )
    readonly property var barGroups: barModel.groups
    readonly property bool isCustomEmptySelection: barModel.mode === "custom" && barModel.emptySelection
    readonly property bool isMultiBarGroup: root.barGroups.length > 1
    readonly property real horizontalLabelMaxWidth: {
        if (root.compactLayout)
            return 28;
        return root.isMultiBarGroup ? 48 : 64;
    }
    readonly property real horizontalAccountLabelMaxWidth: root.compactLayout ? 42 : 76
    readonly property real barLogoSize: {
        if (root.compactLayout)
            return Math.max(12, Math.min(14, root.iconSize - 2));
        return Math.max(14, Math.min(18, root.iconSize));
    }
    readonly property real verticalLogoSize: {
        if (root.compactLayout)
            return Math.max(11, Math.min(13, root.iconSize - 2));
        return Math.max(13, Math.min(16, root.iconSize));
    }
    readonly property real verticalContentWidth: Math.max(18, Math.round(root.widgetThickness - 4))
    readonly property string localizedLoadError: root.loadError ? i18n.tMessage(root.loadError) : ""

    readonly property string scriptPath: {
        const rawUrl = Qt.resolvedUrl("quota.py").toString();
        let path = rawUrl;
        try {
            path = decodeURIComponent(rawUrl);
        } catch (_) {}
        if (path.startsWith("file://"))
            path = path.slice(7);
        if (path && path !== "quota.py")
            return path;
        const dir = pluginService?.availablePlugins?.[pluginId]?.pluginDirectory ?? "";
        return dir ? (dir + "/quota.py") : "quota.py";
    }
    readonly property var quotaCommand: ["python3", root.scriptPath]

    function serviceAccentColor(serviceId) {
        const family = logic.serviceFamily(serviceId);
        if (family === "codex")
            return Theme.primary;
        if (family === "claude")
            return Theme.secondary;
        if (family === "antigravity")
            return Theme.info;
        return Theme.info;
    }

    function remainingColor(serviceStatus, remainingPercent, serviceId) {
        if (serviceStatus === "unavailable")
            return Theme.onSurface_38;
        if (serviceStatus === "inactive")
            return Theme.surfaceVariantText;
        if (remainingPercent <= 10)
            return Theme.error;
        if (remainingPercent <= 20 || serviceStatus === "stale")
            return Theme.warning;
        return serviceAccentColor(serviceId);
    }

    function statusChipBg(status) {
        if (status === "ok")
            return Theme.withAlpha(Theme.success, 0.16);
        if (status === "stale")
            return Theme.withAlpha(Theme.warning, 0.18);
        if (status === "inactive")
            return Theme.withAlpha(Theme.onSurface_38, 0.16);
        return Theme.withAlpha(Theme.error, 0.16);
    }

    function statusChipFg(status) {
        if (status === "ok")
            return Theme.success;
        if (status === "stale")
            return Theme.warning;
        if (status === "inactive")
            return Theme.surfaceVariantText;
        return Theme.error;
    }

    function isWindowPinnedInBar(windowId) {
        const ids = barModel.pinnedWindowIds || barModel.selectedWindowIds || [];
        return ids.indexOf(windowId) !== -1;
    }

    function isServiceFocusedInBar(serviceId) {
        const ids = barModel.selectedServiceIds || [];
        return ids.indexOf(serviceId) !== -1;
    }

    function _loadKnownServiceNames() {
        if (!pluginService || !pluginId || typeof pluginService.loadPluginState !== "function")
            return;
        const stored = pluginService.loadPluginState(pluginId, "serviceNames", {});
        root.knownServiceNames = logic.extractKnownServiceNames(root.services, stored);
    }

    function _persistDiscoveredWindows(serviceList) {
        const mergedNames = logic.extractKnownServiceNames(serviceList, root.knownServiceNames);
        root.knownServiceNames = mergedNames;

        if (!pluginService || !pluginId || typeof pluginService.savePluginState !== "function")
            return;
        const existing = typeof pluginService.loadPluginState === "function"
            ? pluginService.loadPluginState(pluginId, "discoveredWindows", [])
            : [];
        const merged = logic.extractDiscoveredWindows(serviceList, existing);
        if (JSON.stringify(merged) !== JSON.stringify(existing || []))
            pluginService.savePluginState(pluginId, "discoveredWindows", merged);

        const existingNames = typeof pluginService.loadPluginState === "function"
            ? pluginService.loadPluginState(pluginId, "serviceNames", {})
            : {};
        if (JSON.stringify(mergedNames) !== JSON.stringify(existingNames || {}))
            pluginService.savePluginState(pluginId, "serviceNames", mergedNames);
    }

    function _applyQuotaServices(servicesList) {
        const merged = logic.mergeTransientUpdating(root.services, servicesList);
        root.services = merged.services;
        root.loadError = "";
        root.lastCheckedAt = root.nowSec;
        root._persistDiscoveredWindows(merged.services);
        if (merged.needsRetry && !root._transientRetryScheduled) {
            root._transientRetryScheduled = true;
            transientRetryTimer.restart();
        } else if (!merged.needsRetry) {
            root._transientRetryScheduled = false;
        }
    }

    function refresh() {
        if (root._destroyed || root.isRefreshing || root._activeProcess !== null)
            return;

        root.isRefreshing = true;
        root.nowSec = Math.floor(Date.now() / 1000);
        transientRetryTimer.stop();

        const proc = fetchProcessComponent.createObject(root, {
            command: root.quotaCommand.slice()
        });
        if (!proc) {
            root.isRefreshing = false;
            root.hasLoaded = true;
            root.loadError = "Failed to initialize quota fetch process.";
            return;
        }

        root._activeProcess = proc;
        fetchTimeoutTimer.restart();
        proc.running = true;
    }

    function _finishProcess(proc, exitCode, stdoutText, stderrText, timedOut) {
        if (proc._settled)
            return;
        proc._settled = true;

        fetchTimeoutTimer.stop();
        if (root._activeProcess === proc)
            root._activeProcess = null;

        root.isRefreshing = false;
        root.hasLoaded = true;
        root.nowSec = Math.floor(Date.now() / 1000);

        if (timedOut) {
            root.loadError = "Quota script timed out after 15s.";
        } else if (exitCode !== 0) {
            const errMsg = (stderrText || "").trim();
            root.loadError = errMsg
                ? ("quota.py failed (exit " + exitCode + "): " + errMsg.split(/\r?\n/)[0])
                : ("quota.py exited with code " + exitCode + ".");
        } else {
            const result = logic.parsePayload(stdoutText);
            if (!result.ok) {
                root.loadError = result.error;
            } else {
                root._applyQuotaServices(result.services);
            }
        }

        try {
            proc.destroy();
        } catch (_) {}
    }

    function _stopAntigravityRefresh() {
        antigravityRefreshTimer.stop();
        antigravityTimeoutTimer.stop();
        root.isRefreshingAntigravity = false;
        if (root._antigravityProcess) {
            const proc = root._antigravityProcess;
            root._antigravityProcess = null;
            proc._settled = true;
            try {
                proc.running = false;
                proc.destroy();
            } catch (_) {}
        }
    }

    function _scheduleNextAntigravityRefresh(overrideDelayMs) {
        if (root._destroyed || !root._componentReady || !root.antigravityAutoRefresh || !root.surfaceLive) {
            antigravityRefreshTimer.stop();
            return;
        }
        const delayMs = (typeof overrideDelayMs === "number" && Number.isFinite(overrideDelayMs) && overrideDelayMs > 0)
            ? Math.round(overrideDelayMs)
            : logic.nextAntigravityRefreshDelayMs();
        antigravityRefreshTimer.interval = delayMs;
        antigravityRefreshTimer.restart();
    }

    function _syncAntigravityRefresh() {
        if (root._destroyed || !root._componentReady)
            return;
        if (!root.antigravityAutoRefresh || !root.surfaceLive) {
            root._stopAntigravityRefresh();
            return;
        }
        if (root.isRefreshingAntigravity || root._antigravityProcess !== null || antigravityRefreshTimer.running)
            return;

        const nowMs = Date.now();
        if (root._lastAntigravityCheckAt <= 0 || (nowMs - root._lastAntigravityCheckAt) >= logic.antigravityMinIntervalMs) {
            root.triggerAntigravityRefresh();
        } else {
            const elapsed = Math.max(0, nowMs - root._lastAntigravityCheckAt);
            const remaining = Math.max(1000, logic.nextAntigravityRefreshDelayMs() - elapsed);
            root._scheduleNextAntigravityRefresh(remaining);
        }
    }

    function triggerAntigravityRefresh() {
        if (root._destroyed || !root._componentReady || !root.antigravityAutoRefresh || (!root.surfaceLive && !root.interactionActive))
            return;
        if (root.isRefreshingAntigravity || root._antigravityProcess !== null)
            return;

        antigravityRefreshTimer.stop();
        root.isRefreshingAntigravity = true;
        root._lastAntigravityCheckAt = Date.now();

        const proc = antigravityProcessComponent.createObject(root, {
            command: root.quotaCommand.concat(["--refresh-antigravity"])
        });
        if (!proc) {
            root.isRefreshingAntigravity = false;
            root._scheduleNextAntigravityRefresh();
            return;
        }

        root._antigravityProcess = proc;
        antigravityTimeoutTimer.restart();
        proc.running = true;
    }

    function _finishAntigravityProcess(proc, exitCode, stdoutText, stderrText, timedOut) {
        if (proc._settled)
            return;
        proc._settled = true;

        antigravityTimeoutTimer.stop();
        if (root._antigravityProcess === proc)
            root._antigravityProcess = null;
        root.isRefreshingAntigravity = false;
        root._lastAntigravityCheckAt = Date.now();

        if (!root._destroyed && !timedOut && exitCode === 0 && stdoutText && stdoutText.trim().length > 0) {
            const result = logic.parsePayload(stdoutText);
            if (result.ok) {
                root.hasLoaded = true;
                root.nowSec = Math.floor(Date.now() / 1000);
                root._applyQuotaServices(result.services);
            }
        }

        try {
            proc.destroy();
        } catch (_) {}

        root._scheduleNextAntigravityRefresh();
    }

    pillRightClickAction: () => {
        root.refresh();
        root.triggerAntigravityRefresh();
    }

    Component.onCompleted: {
        root._componentReady = true;
        root._loadKnownServiceNames();
        Qt.callLater(root.refresh);
        Qt.callLater(root._syncAntigravityRefresh);
    }

    onPluginServiceChanged: {
        root._loadKnownServiceNames();
    }

    Component.onDestruction: {
        root._destroyed = true;
        refreshTimer.stop();
        fetchTimeoutTimer.stop();
        transientRetryTimer.stop();
        clockTimer.stop();
        root._stopAntigravityRefresh();
        if (root._activeProcess) {
            const proc = root._activeProcess;
            root._activeProcess = null;
            proc._settled = true;
            try {
                proc.running = false;
                proc.destroy();
            } catch (_) {}
        }
    }

    onAntigravityAutoRefreshChanged: {
        if (!root._componentReady || root._destroyed)
            return;
        if (root.antigravityAutoRefresh) {
            root._lastAntigravityCheckAt = 0;
            root._syncAntigravityRefresh();
        } else {
            root._stopAntigravityRefresh();
        }
    }

    onSurfaceLiveChanged: {
        if (!root._componentReady || root._destroyed)
            return;
        if (root.surfaceLive) {
            const age = Math.floor(Date.now() / 1000) - root.lastCheckedAt;
            if (!root.hasLoaded || age >= root.refreshIntervalSec)
                root.refresh();
            root._syncAntigravityRefresh();
        } else if (!root.interactionActive) {
            root._stopAntigravityRefresh();
        }
    }

    onInteractionActiveChanged: {
        if (!root._componentReady || root._destroyed)
            return;
        if (root.interactionActive) {
            root.nowSec = Math.floor(Date.now() / 1000);
            root.refresh();
            root.triggerAntigravityRefresh();
        } else if (!root.surfaceLive) {
            root._stopAntigravityRefresh();
        }
    }

    Timer {
        id: refreshTimer
        interval: root.refreshIntervalSec * 1000
        repeat: true
        running: root.surfaceLive
        onTriggered: root.refresh()
    }

    Timer {
        id: fetchTimeoutTimer
        interval: 15000
        repeat: false
        onTriggered: {
            if (root._activeProcess) {
                const proc = root._activeProcess;
                try {
                    proc.running = false;
                } catch (_) {}
                root._finishProcess(proc, 124, "", "", true);
            }
        }
    }

    Timer {
        id: transientRetryTimer
        interval: 2000
        repeat: false
        onTriggered: {
            root._transientRetryScheduled = false;
            root.refresh();
        }
    }

    Timer {
        id: clockTimer
        interval: 15000
        repeat: true
        running: root.interactionActive
        onTriggered: root.nowSec = Math.floor(Date.now() / 1000)
    }

    Timer {
        id: antigravityRefreshTimer
        interval: logic.antigravityMinIntervalMs
        repeat: false
        onTriggered: root.triggerAntigravityRefresh()
    }

    Timer {
        id: antigravityTimeoutTimer
        interval: 45000
        repeat: false
        onTriggered: {
            if (root._antigravityProcess) {
                const proc = root._antigravityProcess;
                try {
                    proc.running = false;
                } catch (_) {}
                root._finishAntigravityProcess(proc, 124, "", "", true);
            }
        }
    }

    Component {
        id: fetchProcessComponent

        Process {
            id: proc
            running: false

            property bool _settled: false
            property bool _exitSeen: false
            property bool _outSeen: false
            property bool _errSeen: false
            property int _exitCode: -1
            property string _outText: ""
            property string _errText: ""

            function _maybeFinish() {
                if (_settled || !_exitSeen || !_outSeen || !_errSeen)
                    return;
                root._finishProcess(proc, _exitCode, _outText, _errText, false);
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    proc._outText = text || "";
                    proc._outSeen = true;
                    proc._maybeFinish();
                }
            }

            stderr: StdioCollector {
                onStreamFinished: {
                    proc._errText = text || "";
                    proc._errSeen = true;
                    proc._maybeFinish();
                }
            }

            onExited: exitCode => {
                proc._exitCode = exitCode;
                proc._exitSeen = true;
                proc._maybeFinish();
            }
        }
    }

    Component {
        id: antigravityProcessComponent

        Process {
            id: proc
            running: false

            property bool _settled: false
            property bool _exitSeen: false
            property bool _outSeen: false
            property bool _errSeen: false
            property int _exitCode: -1
            property string _outText: ""
            property string _errText: ""

            function _maybeFinish() {
                if (_settled || !_exitSeen || !_outSeen || !_errSeen)
                    return;
                root._finishAntigravityProcess(proc, _exitCode, _outText, _errText, false);
            }

            stdout: StdioCollector {
                onStreamFinished: {
                    proc._outText = text || "";
                    proc._outSeen = true;
                    proc._maybeFinish();
                }
            }

            stderr: StdioCollector {
                onStreamFinished: {
                    proc._errText = text || "";
                    proc._errSeen = true;
                    proc._maybeFinish();
                }
            }

            onExited: exitCode => {
                proc._exitCode = exitCode;
                proc._exitSeen = true;
                proc._maybeFinish();
            }
        }
    }

    horizontalBarPill: Component {
        Row {
            id: hPillRow
            spacing: root.compactLayout ? 4 : Theme.spacingS

            // Loading / Empty / Error / Custom-empty fallback when no bar groups are shown
            Row {
                visible: root.barGroups.length === 0
                spacing: root.compactLayout ? 3 : Theme.spacingXS
                anchors.verticalCenter: parent.verticalCenter

                DIcon {
                    name: root.loadError
                        ? "error_outline"
                        : (root.isCustomEmptySelection ? "tune" : "data_usage")
                    size: root.barLogoSize
                    color: root.loadError ? Theme.error : Theme.surfaceVariantText
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    visible: root.showText
                    text: {
                        if (root.isCustomEmptySelection)
                            return i18n.t("None");
                        if (!root.hasLoaded)
                            return "...";
                        if (root.loadError)
                            return i18n.t("Err");
                        return "--";
                    }
                    font.pixelSize: root.compactLayout ? Math.max(9, Math.round(root.textSize * 0.82)) : root.textSize
                    font.family: Theme.monoFontFamily
                    font.weight: Theme.fontWeightMedium
                    color: root.loadError ? Theme.error : Theme.surfaceVariantText
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Repeater {
                model: root.barGroups

                Row {
                    id: hGroupRow
                    required property var modelData
                    required property int index

                    readonly property var groupEntries: logic.toArray(hGroupRow.modelData ? hGroupRow.modelData.entries : [])
                    readonly property bool useStackedMicroBars: hGroupRow.groupEntries.length > 0
                        && root.indicatorStyle === "bar"
                        && !root.showText
                        && hGroupRow.groupEntries.length <= 3

                    spacing: root.compactLayout ? 3 : Theme.spacingXS
                    anchors.verticalCenter: parent.verticalCenter

                    // Divider between multiple service runs
                    Rectangle {
                        visible: hGroupRow.index > 0
                        width: 1
                        height: Math.max(10, Math.round(root.widgetThickness * (root.compactLayout ? 0.42 : 0.5)))
                        color: Theme.outlineVariant
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    // Real SVG service logo (never CX/AG/CL short code)
                    QuotaServiceLogo {
                        serviceId: hGroupRow.modelData.serviceId
                        size: root.barLogoSize
                        serviceStatus: hGroupRow.modelData.status
                        fallbackColor: root.serviceAccentColor(hGroupRow.modelData.serviceId)
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    TextMetrics {
                        id: hAccountLabelMetrics
                        font.pixelSize: root.compactLayout
                            ? Math.max(8, Math.round(root.textSize * 0.72))
                            : Math.max(9, Math.round(root.textSize * 0.80))
                        font.weight: Theme.fontWeightMedium
                        font.family: Theme.fontFamily
                        text: hGroupRow.modelData.accountBarLabel || ""
                    }

                    // Concise account name when multiple Antigravity accounts exist
                    StyledText {
                        visible: root.showText && Boolean(hGroupRow.modelData.showAccountLabel)
                        text: hGroupRow.modelData.accountBarLabel || ""
                        width: Math.min(Math.ceil(hAccountLabelMetrics.width) + 1, root.horizontalAccountLabelMaxWidth)
                        elide: (text.indexOf("@") !== -1) ? Text.ElideMiddle : Text.ElideRight
                        maximumLineCount: 1
                        font.pixelSize: hAccountLabelMetrics.font.pixelSize
                        font.weight: Theme.fontWeightMedium
                        color: (hGroupRow.modelData.status === "unavailable" || hGroupRow.modelData.status === "inactive")
                            ? Theme.surfaceVariantText
                            : Theme.widgetTextColor
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    // Stacked micro-bars when bar style + text hidden (up to 3 entries per service run)
                    Column {
                        visible: hGroupRow.useStackedMicroBars
                        spacing: root.compactLayout
                            ? (hGroupRow.groupEntries.length > 2 ? 1 : 2)
                            : (hGroupRow.groupEntries.length > 2 ? 2 : 3)
                        anchors.verticalCenter: parent.verticalCenter

                        Repeater {
                            model: hGroupRow.useStackedMicroBars ? hGroupRow.groupEntries : []

                            QuotaIndicator {
                                required property var modelData
                                windowData: modelData.windowData
                                serviceStatus: modelData.serviceStatus
                                indicatorStyle: "bar"
                                showText: false
                                showWindowLabel: root.showWindowLabel
                                compactLayout: root.compactLayout
                                isVertical: false
                                widgetThickness: root.widgetThickness
                                textSize: root.textSize
                                healthyColor: root.serviceAccentColor(hGroupRow.modelData.serviceId)
                                maxLabelWidth: root.horizontalLabelMaxWidth
                                compactStack: hGroupRow.groupEntries.length > 2
                            }
                        }
                    }

                    // Inline window indicators (bar with text, ring, or >3 micro-bars so nothing clips vertically)
                    Row {
                        visible: hGroupRow.groupEntries.length > 0 && !hGroupRow.useStackedMicroBars
                        spacing: root.compactLayout ? 3 : (Theme.spacingXS + 2)
                        anchors.verticalCenter: parent.verticalCenter

                        Repeater {
                            model: (hGroupRow.groupEntries.length > 0 && !hGroupRow.useStackedMicroBars) ? hGroupRow.groupEntries : []

                            QuotaIndicator {
                                required property var modelData
                                windowData: modelData.windowData
                                serviceStatus: modelData.serviceStatus
                                indicatorStyle: root.indicatorStyle
                                showText: root.showText
                                showWindowLabel: root.showWindowLabel
                                compactLayout: root.compactLayout
                                isVertical: false
                                widgetThickness: root.widgetThickness
                                textSize: root.textSize
                                healthyColor: root.serviceAccentColor(hGroupRow.modelData.serviceId)
                                maxLabelWidth: root.horizontalLabelMaxWidth
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    // Unavailable / inactive no-windows fallback for legacy service group with 0 windows
                    QuotaIndicator {
                        visible: hGroupRow.groupEntries.length === 0
                        windowData: null
                        serviceStatus: hGroupRow.modelData.status || "unavailable"
                        indicatorStyle: root.indicatorStyle
                        showText: root.showText
                        showWindowLabel: root.showWindowLabel
                        compactLayout: root.compactLayout
                        isVertical: false
                        widgetThickness: root.widgetThickness
                        textSize: root.textSize
                        healthyColor: root.serviceAccentColor(hGroupRow.modelData.serviceId)
                        maxLabelWidth: root.horizontalLabelMaxWidth
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }

    verticalBarPill: Component {
        Column {
            id: vPillCol
            spacing: root.compactLayout ? 2 : Theme.spacingXS

            // Loading / Empty / Error / Custom-empty fallback
            Column {
                visible: root.barGroups.length === 0
                spacing: 2
                anchors.horizontalCenter: parent.horizontalCenter

                DIcon {
                    name: root.loadError
                        ? "error_outline"
                        : (root.isCustomEmptySelection ? "tune" : "data_usage")
                    size: root.verticalLogoSize
                    color: root.loadError ? Theme.error : Theme.surfaceVariantText
                    anchors.horizontalCenter: parent.horizontalCenter
                }

                StyledText {
                    visible: root.showText
                    text: {
                        if (root.isCustomEmptySelection)
                            return i18n.t("None");
                        if (!root.hasLoaded)
                            return "...";
                        if (root.loadError)
                            return i18n.t("Err");
                        return "--";
                    }
                    font.pixelSize: Math.max(8, Math.round(root.textSize * 0.76))
                    font.family: Theme.monoFontFamily
                    color: root.loadError ? Theme.error : Theme.surfaceVariantText
                    anchors.horizontalCenter: parent.horizontalCenter
                }
            }

            Repeater {
                model: root.barGroups

                Column {
                    id: vGroupCol
                    required property var modelData
                    required property int index

                    readonly property var groupEntries: logic.toArray(vGroupCol.modelData ? vGroupCol.modelData.entries : [])

                    width: root.verticalContentWidth
                    spacing: root.compactLayout ? 2 : 3
                    anchors.horizontalCenter: parent.horizontalCenter

                    Rectangle {
                        visible: vGroupCol.index > 0
                        width: Math.max(12, Math.min(22, Math.round(root.widgetThickness * 0.55)))
                        height: 1
                        color: Theme.outlineVariant
                        anchors.horizontalCenter: parent.horizontalCenter
                    }

                    // Real SVG service logo (never CX/AG/CL short code)
                    QuotaServiceLogo {
                        serviceId: vGroupCol.modelData.serviceId
                        size: root.verticalLogoSize
                        serviceStatus: vGroupCol.modelData.status
                        fallbackColor: root.serviceAccentColor(vGroupCol.modelData.serviceId)
                        anchors.horizontalCenter: parent.horizontalCenter
                    }

                    StyledText {
                        visible: root.showText && Boolean(vGroupCol.modelData.showAccountLabel)
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        elide: (text.indexOf("@") !== -1) ? Text.ElideMiddle : Text.ElideRight
                        maximumLineCount: 1
                        text: vGroupCol.modelData.accountBarLabel || ""
                        font.pixelSize: root.compactLayout
                            ? Math.max(7, Math.round(root.textSize * 0.68))
                            : Math.max(8, Math.round(root.textSize * 0.74))
                        font.weight: Theme.fontWeightMedium
                        color: (vGroupCol.modelData.status === "unavailable" || vGroupCol.modelData.status === "inactive")
                            ? Theme.surfaceVariantText
                            : Theme.widgetTextColor
                    }

                    Repeater {
                        model: vGroupCol.groupEntries

                        QuotaIndicator {
                            required property var modelData
                            windowData: modelData.windowData
                            serviceStatus: modelData.serviceStatus
                            indicatorStyle: root.indicatorStyle
                            showText: root.showText
                            showWindowLabel: root.showWindowLabel
                            compactLayout: root.compactLayout
                            isVertical: true
                            widgetThickness: root.widgetThickness
                            textSize: root.textSize
                            healthyColor: root.serviceAccentColor(vGroupCol.modelData.serviceId)
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }

                    QuotaIndicator {
                        visible: vGroupCol.groupEntries.length === 0
                        windowData: null
                        serviceStatus: vGroupCol.modelData.status || "unavailable"
                        indicatorStyle: root.indicatorStyle
                        showText: root.showText
                        showWindowLabel: root.showWindowLabel
                        compactLayout: root.compactLayout
                        isVertical: true
                        widgetThickness: root.widgetThickness
                        textSize: root.textSize
                        healthyColor: root.serviceAccentColor(vGroupCol.modelData.serviceId)
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }
            }
        }
    }

    popoutContent: Component {
        PopoutComponent {
            id: popout

            headerText: i18n.t("Quota Monitor")
            detailsText: {
                if (root.isRefreshing && !root.hasLoaded)
                    return i18n.t("Checking subscription usage...");
                if (root.lastCheckedAt > 0)
                    return logic.formatCheckedSummary(root.lastCheckedAt, root.nowSec, i18n.effectiveLocale);
                if (root.loadError)
                    return i18n.t("Unable to load quota data");
                return i18n.t("Subscription rate limits");
            }

            headerActions: Component {
                DRefreshButton {
                    busy: root.isRefreshing || root.isRefreshingAntigravity
                    tooltipText: i18n.t("Refresh quota")
                    onClicked: {
                        root.refresh();
                        root.triggerAntigravityRefresh();
                    }
                }
            }

            DFlickable {
                width: parent.width
                implicitHeight: Math.min(popoutBody.implicitHeight, 560)
                height: implicitHeight
                contentWidth: width
                contentHeight: popoutBody.implicitHeight
                interactive: contentHeight > height
                wheelEnabled: contentHeight > height
                clip: true

                Column {
                    id: popoutBody
                    width: parent.width
                    spacing: Theme.spacingM

                    // Error banner (shown on script/JSON failure; cached services if any still show below)
                    Rectangle {
                        visible: root.loadError !== ""
                        width: parent.width
                        implicitHeight: errorRow.implicitHeight + Theme.spacingM * 2
                        radius: Theme.cornerRadiusM
                        color: Theme.withAlpha(Theme.error, 0.14)
                        border.width: Theme.outlineWidth
                        border.color: Theme.withAlpha(Theme.error, 0.4)

                        Row {
                            id: errorRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.margins: Theme.spacingM
                            spacing: Theme.spacingS

                            DIcon {
                                name: "error_outline"
                                size: Theme.iconSizeSmall + 2
                                color: Theme.error
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Column {
                                width: parent.width - Theme.iconSizeSmall - Theme.spacingS - 4
                                spacing: 2

                                StyledText {
                                    width: parent.width
                                    text: i18n.t("Failed to refresh quota")
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Theme.fontWeightMedium
                                    color: Theme.error
                                }

                                StyledText {
                                    width: parent.width
                                    text: root.localizedLoadError
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceText
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    // Notice when custom mode has no windows selected for the bar (popout still shows all services)
                    Rectangle {
                        visible: root.isCustomEmptySelection
                        width: parent.width
                        implicitHeight: customEmptyRow.implicitHeight + Theme.spacingS * 2
                        radius: Theme.cornerRadiusM
                        color: Theme.withAlpha(Theme.info, 0.12)
                        border.width: Theme.outlineWidth
                        border.color: Theme.withAlpha(Theme.info, 0.32)

                        Row {
                            id: customEmptyRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.margins: Theme.spacingS
                            spacing: Theme.spacingS

                            DIcon {
                                name: "tune"
                                size: Theme.iconSizeSmall + 2
                                color: Theme.info
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Column {
                                width: parent.width - Theme.iconSizeSmall - Theme.spacingS - 4
                                spacing: 2

                                StyledText {
                                    width: parent.width
                                    text: i18n.t("No bar windows selected")
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Theme.fontWeightMedium
                                    color: Theme.surfaceText
                                }

                                StyledText {
                                    width: parent.width
                                    text: i18n.t("Custom bar mode is active with no windows checked. Select one or more windows in plugin settings to show them in the bar.")
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: Theme.surfaceVariantText
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    // Initial loading state
                    Rectangle {
                        visible: !root.hasLoaded && root.isRefreshing
                        width: parent.width
                        implicitHeight: loadingRow.implicitHeight + Theme.spacingL * 2
                        radius: Theme.cornerRadiusL
                        color: Theme.cardSurface
                        border.width: Theme.outlineWidth
                        border.color: Theme.outlineVariant

                        Row {
                            id: loadingRow
                            anchors.centerIn: parent
                            spacing: Theme.spacingS

                            DSpinner {
                                size: Theme.iconSizeSmall
                                color: Theme.primary
                                running: parent.parent.visible
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            StyledText {
                                text: i18n.t("Loading subscription quota...")
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceVariantText
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    // Empty state
                    Rectangle {
                        visible: root.hasLoaded && root.services.length === 0 && root.loadError === ""
                        width: parent.width
                        implicitHeight: emptyCol.implicitHeight + Theme.spacingL * 2
                        radius: Theme.cornerRadiusL
                        color: Theme.cardSurface
                        border.width: Theme.outlineWidth
                        border.color: Theme.outlineVariant

                        Column {
                            id: emptyCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.margins: Theme.spacingL
                            spacing: Theme.spacingS

                            DIcon {
                                name: "hourglass_empty"
                                size: Theme.iconSize
                                color: Theme.surfaceVariantText
                                anchors.horizontalCenter: parent.horizontalCenter
                            }

                            StyledText {
                                width: parent.width
                                text: i18n.t("No quota services detected")
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Theme.fontWeightMedium
                                color: Theme.surfaceText
                                horizontalAlignment: Text.AlignHCenter
                            }

                            StyledText {
                                width: parent.width
                                text: i18n.t("Sign in to Codex, or enable status line reporting in Claude Code or Antigravity, then refresh.")
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.surfaceVariantText
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                            }
                        }
                    }

                    // All detected services & ALL windows (always full in popout)
                    Repeater {
                        model: root.services

                        Rectangle {
                            id: serviceCard
                            required property var modelData

                            readonly property color svcAccent: root.serviceAccentColor(modelData.id)

                            width: parent.width
                            implicitHeight: cardCol.implicitHeight + Theme.spacingM * 2
                            radius: Theme.cornerRadiusL
                            color: Theme.cardSurface
                            border.width: Theme.outlineWidth
                            border.color: Theme.outlineVariant

                            Column {
                                id: cardCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: Theme.spacingM
                                spacing: Theme.spacingS

                                // Service header with real SVG logo
                                Item {
                                    width: parent.width
                                    height: Math.max(serviceTitleRow.implicitHeight, statusPill.implicitHeight)

                                    Row {
                                        id: serviceTitleRow
                                        anchors.left: parent.left
                                        anchors.right: statusPill.left
                                        anchors.rightMargin: Theme.spacingS
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: Theme.spacingS

                                        Rectangle {
                                            width: 28
                                            height: 28
                                            radius: Theme.cornerRadiusS
                                            color: serviceCard.modelData.status === "inactive"
                                                ? Theme.chipSurface
                                                : Theme.withAlpha(serviceCard.svcAccent, 0.14)
                                            anchors.verticalCenter: parent.verticalCenter

                                            QuotaServiceLogo {
                                                anchors.centerIn: parent
                                                serviceId: serviceCard.modelData.id
                                                size: 18
                                                serviceStatus: serviceCard.modelData.status
                                                fallbackColor: serviceCard.svcAccent
                                            }
                                        }

                                        Column {
                                            id: serviceTitleCol
                                            width: Math.max(0, serviceTitleRow.width - 28 - Theme.spacingS)
                                            spacing: 1
                                            anchors.verticalCenter: parent.verticalCenter

                                            Row {
                                                id: serviceNameRow
                                                width: parent.width
                                                spacing: Theme.spacingXS

                                                StyledText {
                                                    text: serviceCard.modelData.name
                                                    width: Math.min(
                                                        implicitWidth,
                                                        Math.max(
                                                            0,
                                                            serviceNameRow.width
                                                                - (barTagPill.visible ? (barTagPill.implicitWidth + Theme.spacingXS) : 0)
                                                        )
                                                    )
                                                    elide: serviceCard.modelData.isAntigravityAccount ? Text.ElideMiddle : Text.ElideRight
                                                    maximumLineCount: 1
                                                    font.pixelSize: Theme.fontSizeMedium
                                                    font.weight: Theme.fontWeightBold
                                                    color: Theme.surfaceText
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }

                                                Rectangle {
                                                    id: barTagPill
                                                    visible: root.isServiceFocusedInBar(serviceCard.modelData.id)
                                                        && (root.services.length > 1 || root.serviceMode === "custom")
                                                    radius: height / 2
                                                    color: Theme.chipSurface
                                                    implicitWidth: barTagText.implicitWidth + Theme.spacingS
                                                    implicitHeight: barTagText.implicitHeight + 4
                                                    anchors.verticalCenter: parent.verticalCenter

                                                    StyledText {
                                                        id: barTagText
                                                        anchors.centerIn: parent
                                                        text: i18n.tCtx("popoutBadge", "Bar")
                                                        font.pixelSize: Theme.fontSizeXSmall
                                                        font.weight: Theme.fontWeightMedium
                                                        color: Theme.surfaceVariantText
                                                    }
                                                }
                                            }

                                            StyledText {
                                                readonly property string updatedText: logic.formatServiceUpdatedSummary(
                                                    serviceCard.modelData.status,
                                                    serviceCard.modelData.hasWindows,
                                                    serviceCard.modelData.updatedAt,
                                                    root.nowSec,
                                                    i18n.effectiveLocale
                                                )
                                                readonly property string subtitleText: {
                                                    if (serviceCard.modelData.isAntigravityAccount)
                                                        return updatedText ? ("Antigravity · " + updatedText) : "Antigravity";
                                                    return updatedText;
                                                }
                                                visible: subtitleText !== ""
                                                width: parent.width
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                                text: subtitleText
                                                font.pixelSize: Theme.fontSizeXSmall
                                                color: Theme.surfaceVariantText
                                            }
                                        }
                                    }

                                    Rectangle {
                                        id: statusPill
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        radius: height / 2
                                        color: root.statusChipBg(serviceCard.modelData.status)
                                        implicitWidth: statusPillText.implicitWidth + Theme.spacingS * 2
                                        implicitHeight: statusPillText.implicitHeight + 6

                                        StyledText {
                                            id: statusPillText
                                            anchors.centerIn: parent
                                            text: logic.statusLabel(
                                                serviceCard.modelData.status,
                                                i18n.effectiveLocale,
                                                serviceCard.modelData.hasWindows
                                            )
                                            font.pixelSize: Theme.fontSizeXSmall
                                            font.weight: Theme.fontWeightMedium
                                            color: root.statusChipFg(serviceCard.modelData.status)
                                        }
                                    }
                                }

                                // Account sources for per-account services (e.g. Antigravity Hub, T3 Code)
                                Flow {
                                    visible: Boolean(serviceCard.modelData.hasSources)
                                    width: parent.width
                                    spacing: Theme.spacingXS

                                    Repeater {
                                        model: logic.toArray(serviceCard.modelData.sources)

                                        Rectangle {
                                            id: cardSourceChip
                                            required property string modelData

                                            readonly property bool isHub: logic.isHubAccountSource(modelData)
                                            readonly property real maxChipTextWidth: Math.max(0, cardCol.width - 12)

                                            radius: Theme.cornerRadiusXS
                                            color: isHub
                                                ? Theme.withAlpha(serviceCard.svcAccent, 0.16)
                                                : Theme.chipSurface
                                            border.width: isHub ? 0 : Theme.outlineWidth
                                            border.color: Theme.outlineVariant
                                            implicitWidth: Math.min(cardCol.width, cardSourceChipText.implicitWidth + 12)
                                            implicitHeight: cardSourceChipText.implicitHeight + 4

                                            StyledText {
                                                id: cardSourceChipText
                                                anchors.centerIn: parent
                                                width: Math.min(implicitWidth, cardSourceChip.maxChipTextWidth)
                                                text: logic.accountSourceLabel(cardSourceChip.modelData, i18n.effectiveLocale)
                                                font.pixelSize: Theme.fontSizeXSmall
                                                font.weight: Theme.fontWeightMedium
                                                color: cardSourceChip.isHub ? serviceCard.svcAccent : Theme.surfaceVariantText
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                            }
                                        }
                                    }
                                }

                                // Localized backend status message
                                StyledText {
                                    visible: serviceCard.modelData.status !== "inactive"
                                        && serviceCard.modelData.message !== ""
                                        && (serviceCard.modelData.status !== "ok" || !serviceCard.modelData.hasWindows)
                                    width: parent.width
                                    text: i18n.tMessage(serviceCard.modelData.message)
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: serviceCard.modelData.status === "stale"
                                        ? Theme.warning
                                        : Theme.surfaceVariantText
                                    wrapMode: Text.WordWrap
                                }

                                // Legacy combined Antigravity card: quota windows reflect the active agy CLI account
                                Item {
                                    visible: serviceCard.modelData.id === "antigravity"
                                        && serviceCard.modelData.hasWindows
                                        && serviceCard.modelData.hasAccounts
                                    width: parent.width
                                    height: Math.max(cliQuotaHeaderRow.implicitHeight, cliQuotaScopePill.implicitHeight)

                                    Row {
                                        id: cliQuotaHeaderRow
                                        anchors.left: parent.left
                                        anchors.right: cliQuotaScopePill.left
                                        anchors.rightMargin: Theme.spacingS
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: Theme.spacingXS

                                        DIcon {
                                            name: "terminal"
                                            size: Theme.fontSizeSmall + 1
                                            color: Theme.surfaceVariantText
                                            anchors.verticalCenter: parent.verticalCenter
                                        }

                                        StyledText {
                                            text: i18n.t("CLI Quota")
                                            font.pixelSize: Theme.fontSizeXSmall
                                            font.weight: Theme.fontWeightBold
                                            color: Theme.surfaceVariantText
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                            width: Math.max(0, cliQuotaHeaderRow.width - (Theme.fontSizeSmall + 1) - Theme.spacingXS)
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    Rectangle {
                                        id: cliQuotaScopePill
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        radius: Theme.cornerRadiusXS
                                        color: Theme.chipSurface
                                        implicitWidth: cliQuotaScopeText.implicitWidth + 10
                                        implicitHeight: cliQuotaScopeText.implicitHeight + 4

                                        StyledText {
                                            id: cliQuotaScopeText
                                            anchors.centerIn: parent
                                            text: i18n.t("Current agy CLI")
                                            font.pixelSize: Theme.fontSizeXSmall
                                            font.weight: Theme.fontWeightMedium
                                            color: Theme.surfaceVariantText
                                        }
                                    }
                                }

                                StyledText {
                                    visible: serviceCard.modelData.id === "antigravity"
                                        && !serviceCard.modelData.hasWindows
                                        && serviceCard.modelData.hasAccounts
                                    width: parent.width
                                    text: i18n.t("Quota windows reflect the active agy CLI account.")
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: Theme.surfaceVariantText
                                    wrapMode: Text.WordWrap
                                }

                                // All quota windows for this service
                                Repeater {
                                    model: serviceCard.modelData.windows

                                    Rectangle {
                                        id: windowTile
                                        required property var modelData

                                        readonly property real remPct: modelData.remainingPercent
                                        readonly property real usedPct: modelData.usedPercent
                                        readonly property color fillCol: root.remainingColor(
                                            serviceCard.modelData.status,
                                            remPct,
                                            serviceCard.modelData.id
                                        )
                                        readonly property string friendlyTitle: logic.windowFriendlyName(
                                            serviceCard.modelData.id,
                                            modelData.label,
                                            modelData.minutes,
                                            i18n.effectiveLocale
                                        )
                                        readonly property bool pinnedInBar: root.serviceMode === "custom"
                                            && root.isWindowPinnedInBar(modelData.id)

                                        width: parent.width
                                        implicitHeight: windowCol.implicitHeight + Theme.spacingS * 2
                                        radius: Theme.cornerRadiusM
                                        color: Theme.chipSurface

                                        Column {
                                            id: windowCol
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            anchors.margins: Theme.spacingS
                                            spacing: Theme.spacingXS + 2

                                            // Label + remaining / used readout
                                            Item {
                                                width: parent.width
                                                height: Math.max(winLabelRow.implicitHeight, winPctRow.implicitHeight)

                                                Row {
                                                    id: winLabelRow
                                                    anchors.left: parent.left
                                                    anchors.right: winPctRow.left
                                                    anchors.rightMargin: Theme.spacingS
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    spacing: Theme.spacingXS

                                                    Rectangle {
                                                        id: winGroupBadge
                                                        visible: windowTile.modelData.modelGroupBadge !== ""
                                                        radius: Theme.cornerRadiusXS
                                                        color: serviceCard.modelData.status === "inactive"
                                                            ? Theme.withAlpha(Theme.surfaceVariantText, 0.14)
                                                            : Theme.withAlpha(Theme.primary, 0.14)
                                                        implicitWidth: groupTagText.implicitWidth + 8
                                                        implicitHeight: groupTagText.implicitHeight + 4
                                                        anchors.verticalCenter: parent.verticalCenter

                                                        StyledText {
                                                            id: groupTagText
                                                            anchors.centerIn: parent
                                                            text: windowTile.modelData.modelGroupBadge
                                                            font.pixelSize: Theme.fontSizeXSmall
                                                            font.weight: Theme.fontWeightBold
                                                            color: serviceCard.modelData.status === "inactive"
                                                                ? Theme.surfaceVariantText
                                                                : Theme.primary
                                                        }
                                                    }

                                                    Rectangle {
                                                        id: winDurationBadge
                                                        visible: windowTile.modelData.durationLabel !== ""
                                                        radius: Theme.cornerRadiusXS
                                                        color: Theme.withAlpha(windowTile.fillCol, 0.16)
                                                        implicitWidth: shortTag.implicitWidth + 10
                                                        implicitHeight: shortTag.implicitHeight + 4
                                                        anchors.verticalCenter: parent.verticalCenter

                                                        StyledText {
                                                            id: shortTag
                                                            anchors.centerIn: parent
                                                            text: windowTile.modelData.durationLabel
                                                            font.pixelSize: Theme.fontSizeXSmall
                                                            font.family: Theme.monoFontFamily
                                                            font.weight: Theme.fontWeightBold
                                                            color: windowTile.fillCol
                                                        }
                                                    }

                                                    StyledText {
                                                        text: windowTile.friendlyTitle
                                                        width: Math.max(
                                                            0,
                                                            winLabelRow.width
                                                                - (winGroupBadge.visible ? (winGroupBadge.width + winLabelRow.spacing) : 0)
                                                                - (winDurationBadge.visible ? (winDurationBadge.width + winLabelRow.spacing) : 0)
                                                                - (winPinnedDot.visible ? (winPinnedDot.width + winLabelRow.spacing) : 0)
                                                        )
                                                        elide: Text.ElideRight
                                                        maximumLineCount: 1
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        font.weight: Theme.fontWeightMedium
                                                        color: Theme.surfaceText
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    DIcon {
                                                        id: winPinnedDot
                                                        visible: windowTile.pinnedInBar
                                                        name: "push_pin"
                                                        size: Theme.fontSizeSmall
                                                        color: serviceCard.modelData.status === "inactive"
                                                            ? Theme.surfaceVariantText
                                                            : Theme.primary
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }

                                                Row {
                                                    id: winPctRow
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    spacing: Theme.spacingXS

                                                    StyledText {
                                                        text: i18n.t("%1 left", [logic.formatPercentDetailed(windowTile.remPct)])
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        font.family: Theme.monoFontFamily
                                                        font.weight: Theme.fontWeightBold
                                                        color: windowTile.fillCol
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    StyledText {
                                                        text: i18n.t("(%1 used)", [logic.formatPercentDetailed(windowTile.usedPct)])
                                                        font.pixelSize: Theme.fontSizeXSmall
                                                        font.family: Theme.monoFontFamily
                                                        color: Theme.surfaceVariantText
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                            }

                                            // Progress bar (remaining quota)
                                            Rectangle {
                                                width: parent.width
                                                height: 6
                                                radius: height / 2
                                                color: Theme.withAlpha(windowTile.fillCol, 0.2)
                                                clip: true

                                                Rectangle {
                                                    anchors.left: parent.left
                                                    anchors.top: parent.top
                                                    anchors.bottom: parent.bottom
                                                    width: Math.round(parent.width * (windowTile.remPct / 100))
                                                    radius: height / 2
                                                    color: windowTile.fillCol
                                                    opacity: (serviceCard.modelData.status === "stale" || serviceCard.modelData.status === "inactive") ? 0.78 : 1.0

                                                    Behavior on width {
                                                        enabled: !Theme.reduceMotion
                                                        NumberAnimation {
                                                            duration: Theme.shortDuration
                                                            easing.type: Easing.OutCubic
                                                        }
                                                    }
                                                }
                                            }

                                            // Reset timestamp + raw bucket tag (if labeled & distinct from title)
                                            Item {
                                                width: parent.width
                                                height: Math.max(resetRow.implicitHeight, bucketTagText.implicitHeight)

                                                Row {
                                                    id: resetRow
                                                    anchors.left: parent.left
                                                    anchors.right: bucketTagText.visible ? bucketTagText.left : parent.right
                                                    anchors.rightMargin: bucketTagText.visible ? Theme.spacingS : 0
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    spacing: Theme.spacingXS

                                                    DIcon {
                                                        name: "schedule"
                                                        size: Theme.fontSizeSmall + 1
                                                        color: Theme.surfaceVariantText
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    StyledText {
                                                        text: logic.formatResetSummary(windowTile.modelData.resetsAt, root.nowSec, i18n.effectiveLocale)
                                                        font.pixelSize: Theme.fontSizeXSmall
                                                        color: Theme.surfaceVariantText
                                                        elide: Text.ElideRight
                                                        width: Math.max(0, resetRow.width - Theme.fontSizeSmall - Theme.spacingXS - 2)
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }

                                                StyledText {
                                                    id: bucketTagText
                                                    visible: windowTile.modelData.hasLabel && windowTile.modelData.label !== windowTile.friendlyTitle
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: windowTile.modelData.label
                                                    font.pixelSize: Theme.fontSizeXSmall
                                                    font.family: Theme.monoFontFamily
                                                    color: Theme.surfaceVariantText
                                                }
                                            }
                                        }
                                    }
                                }

                                // Deduplicated detected accounts & sources (optional, e.g. Antigravity Hub / T3 Code)
                                Column {
                                    visible: Boolean(serviceCard.modelData.hasAccounts)
                                    width: parent.width
                                    spacing: Theme.spacingXS + 2

                                    Row {
                                        width: parent.width
                                        spacing: Theme.spacingXS

                                        DIcon {
                                            name: "person"
                                            size: Theme.fontSizeSmall + 1
                                            color: Theme.surfaceVariantText
                                            anchors.verticalCenter: parent.verticalCenter
                                        }

                                        StyledText {
                                            text: i18n.t("Detected accounts (%1)", [logic.toArray(serviceCard.modelData.accounts).length])
                                            font.pixelSize: Theme.fontSizeXSmall
                                            font.weight: Theme.fontWeightBold
                                            color: Theme.surfaceVariantText
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                            width: Math.max(0, parent.width - (Theme.fontSizeSmall + 1) - Theme.spacingXS)
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    Rectangle {
                                        width: parent.width
                                        implicitHeight: accountsListCol.implicitHeight + Theme.spacingS * 2
                                        radius: Theme.cornerRadiusM
                                        color: Theme.chipSurface

                                        Column {
                                            id: accountsListCol
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            anchors.margins: Theme.spacingS
                                            spacing: Theme.spacingS

                                            Repeater {
                                                model: logic.toArray(serviceCard.modelData.accounts)

                                                Column {
                                                    id: accountEntryCol
                                                    required property var modelData
                                                    required property int index

                                                    readonly property var entrySources: logic.toArray(accountEntryCol.modelData ? accountEntryCol.modelData.sources : [])

                                                    width: parent.width
                                                    spacing: Theme.spacingXS

                                                    Rectangle {
                                                        visible: accountEntryCol.index > 0
                                                        width: parent.width
                                                        height: 1
                                                        color: Theme.outlineVariant
                                                        opacity: 0.6
                                                    }

                                                    StyledText {
                                                        width: parent.width
                                                        text: accountEntryCol.modelData ? accountEntryCol.modelData.email : ""
                                                        font.pixelSize: Theme.fontSizeSmall
                                                        font.family: Theme.monoFontFamily
                                                        font.weight: Theme.fontWeightMedium
                                                        color: Theme.surfaceText
                                                        elide: Text.ElideMiddle
                                                        maximumLineCount: 1
                                                    }

                                                    Flow {
                                                        visible: accountEntryCol.entrySources.length > 0
                                                        width: parent.width
                                                        spacing: Theme.spacingXS

                                                        Repeater {
                                                            model: accountEntryCol.entrySources

                                                            Rectangle {
                                                                id: sourceChip
                                                                required property string modelData

                                                                readonly property bool isHub: logic.isHubAccountSource(modelData)
                                                                readonly property real maxChipTextWidth: Math.max(0, accountsListCol.width - 12)

                                                                radius: Theme.cornerRadiusXS
                                                                color: isHub
                                                                    ? Theme.withAlpha(serviceCard.svcAccent, 0.16)
                                                                    : Theme.cardSurface
                                                                border.width: isHub ? 0 : Theme.outlineWidth
                                                                border.color: Theme.outlineVariant
                                                                implicitWidth: Math.min(accountsListCol.width, sourceChipText.implicitWidth + 12)
                                                                implicitHeight: sourceChipText.implicitHeight + 4

                                                                StyledText {
                                                                    id: sourceChipText
                                                                    anchors.centerIn: parent
                                                                    width: Math.min(implicitWidth, sourceChip.maxChipTextWidth)
                                                                    text: logic.accountSourceLabel(sourceChip.modelData, i18n.effectiveLocale)
                                                                    font.pixelSize: Theme.fontSizeXSmall
                                                                    font.weight: Theme.fontWeightMedium
                                                                    color: sourceChip.isHub ? serviceCard.svcAccent : Theme.surfaceVariantText
                                                                    elide: Text.ElideRight
                                                                    maximumLineCount: 1
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
