import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "quotaMonitor"

    QuotaLogic {
        id: logic
    }

    QuotaI18n {
        id: i18n
        pluginId: root.pluginId
        languageMode: root.currentLanguageMode
    }

    property string currentLanguageMode: "auto"
    property string currentServiceMode: "auto"
    property bool currentShowText: true
    property var selectedWindows: []
    property var discoveredWindows: []
    property var knownServiceNames: ({})
    property var liveServices: []
    property bool isScanning: false
    property string scanStatusText: ""
    property string scanErrorRaw: ""
    property int discoveredLiveCount: -1
    property var _scanProcess: null

    readonly property var windowCatalog: logic.buildWindowCatalog(
        root.liveServices,
        root.discoveredWindows,
        root.selectedWindows,
        i18n.effectiveLocale,
        root.knownServiceNames
    )

    readonly property var selectedDescriptors: {
        const out = [];
        const ids = logic.normalizeSelectedWindowIds(root.selectedWindows);
        for (let i = 0; i < ids.length; i++)
            out.push(logic.describeWindowId(
                ids[i],
                root.liveServices,
                i18n.effectiveLocale,
                root.discoveredWindows,
                root.knownServiceNames
            ));
        return out;
    }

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

    function serviceStatusBg(detected, status) {
        if (!detected)
            return Theme.withAlpha(Theme.onSurface_38, 0.14);
        if (status === "ok")
            return Theme.withAlpha(Theme.success, 0.16);
        if (status === "stale")
            return Theme.withAlpha(Theme.warning, 0.18);
        if (status === "inactive")
            return Theme.withAlpha(Theme.onSurface_38, 0.16);
        return Theme.withAlpha(Theme.error, 0.16);
    }

    function serviceStatusFg(detected, status) {
        if (!detected)
            return Theme.surfaceVariantText;
        if (status === "ok")
            return Theme.success;
        if (status === "stale")
            return Theme.warning;
        if (status === "inactive")
            return Theme.surfaceVariantText;
        return Theme.error;
    }

    function syncFromStorage() {
        currentLanguageMode = root.loadValue("languageMode", "auto") || "auto";
        currentServiceMode = root.loadValue("serviceMode", "auto") || "auto";
        const rawShowText = root.loadValue("showText", true);
        currentShowText = rawShowText !== undefined ? Boolean(rawShowText) : true;
        selectedWindows = logic.normalizeSelectedWindowIds(root.loadValue("selectedWindows", []));
        discoveredWindows = logic.toArray(root.loadState("discoveredWindows", []));
        knownServiceNames = logic.extractKnownServiceNames([], root.loadState("serviceNames", {}));
    }

    function saveSelectedWindows(nextIds) {
        const clean = logic.normalizeSelectedWindowIds(nextIds);
        root.selectedWindows = clean;
        root.saveValue("selectedWindows", clean);
    }

    function toggleWindow(windowId) {
        const id = logic.canonicalizeWindowId(windowId);
        if (!id)
            return;
        const next = root.selectedWindows.slice();
        const idx = next.indexOf(id);
        if (idx >= 0)
            next.splice(idx, 1);
        else
            next.push(id);
        saveSelectedWindows(next);
    }

    function moveSelectedWindow(index, delta) {
        const target = index + delta;
        if (index < 0 || index >= root.selectedWindows.length)
            return;
        if (target < 0 || target >= root.selectedWindows.length)
            return;
        const next = root.selectedWindows.slice();
        const tmp = next[index];
        next[index] = next[target];
        next[target] = tmp;
        saveSelectedWindows(next);
    }

    function removeSelectedWindow(windowId) {
        const next = root.selectedWindows.filter(function (id) {
            return id !== windowId;
        });
        saveSelectedWindows(next);
    }

    function selectAllDetectedWindows() {
        const next = root.selectedWindows.slice();
        const seen = {};
        for (let i = 0; i < next.length; i++)
            seen[next[i]] = true;

        const svcs = logic.toArray(root.liveServices);
        for (let s = 0; s < svcs.length; s++) {
            const wins = logic.toArray(svcs[s].windows);
            for (let w = 0; w < wins.length; w++) {
                const id = wins[w].id;
                if (id && !seen[id]) {
                    seen[id] = true;
                    next.push(id);
                }
            }
        }
        saveSelectedWindows(next);
    }

    function scanLiveWindows() {
        if (root.isScanning || root._scanProcess !== null)
            return;
        root.isScanning = true;
        root.scanErrorRaw = "";

        const proc = scanProcessComponent.createObject(root, {
            command: root.quotaCommand.slice()
        });
        if (!proc) {
            root.isScanning = false;
            root.scanErrorRaw = "Failed to initialize quota fetch process.";
            return;
        }
        root._scanProcess = proc;
        scanTimeoutTimer.restart();
        proc.running = true;
    }

    function _finishScan(proc, exitCode, stdoutText, stderrText, timedOut) {
        if (proc._settled)
            return;
        proc._settled = true;
        scanTimeoutTimer.stop();
        if (root._scanProcess === proc)
            root._scanProcess = null;
        root.isScanning = false;

        if (timedOut) {
            root.scanErrorRaw = "Quota script timed out after 15s.";
        } else if (exitCode !== 0) {
            const errMsg = (stderrText || "").trim();
            root.scanErrorRaw = errMsg
                ? ("quota.py failed (exit " + exitCode + "): " + errMsg.split(/\r?\n/)[0])
                : ("quota.py exited with code " + exitCode + ".");
        } else {
            const parsed = logic.parsePayload(stdoutText);
            if (!parsed.ok) {
                root.scanErrorRaw = parsed.error;
            } else {
                root.liveServices = parsed.services;
                let count = 0;
                for (let s = 0; s < parsed.services.length; s++)
                    count += logic.toArray(parsed.services[s].windows).length;
                root.discoveredLiveCount = count;
                root.scanErrorRaw = "";

                const merged = logic.extractDiscoveredWindows(parsed.services, root.discoveredWindows);
                root.discoveredWindows = merged;
                root.saveState("discoveredWindows", merged);

                const mergedNames = logic.extractKnownServiceNames(parsed.services, root.knownServiceNames);
                root.knownServiceNames = mergedNames;
                root.saveState("serviceNames", mergedNames);
            }
        }

        try {
            proc.destroy();
        } catch (_) {}
    }

    Component.onCompleted: {
        syncFromStorage();
        Qt.callLater(scanLiveWindows);
    }

    Component.onDestruction: {
        scanTimeoutTimer.stop();
        if (root._scanProcess) {
            const proc = root._scanProcess;
            root._scanProcess = null;
            proc._settled = true;
            try {
                proc.running = false;
                proc.destroy();
            } catch (_) {}
        }
    }

    onPluginServiceChanged: {
        syncFromStorage();
    }

    Connections {
        target: root.pluginService
        enabled: root.pluginService !== null

        function onPluginDataChanged(changedPluginId) {
            if (changedPluginId === root.pluginId)
                root.syncFromStorage();
        }

        function onPluginStateChanged(changedPluginId) {
            if (changedPluginId === root.pluginId) {
                root.discoveredWindows = logic.toArray(root.loadState("discoveredWindows", []));
                root.knownServiceNames = logic.extractKnownServiceNames([], root.loadState("serviceNames", {}));
            }
        }
    }

    Timer {
        id: scanTimeoutTimer
        interval: 15000
        repeat: false
        onTriggered: {
            if (root._scanProcess) {
                const proc = root._scanProcess;
                try {
                    proc.running = false;
                } catch (_) {}
                root._finishScan(proc, 124, "", "", true);
            }
        }
    }

    Component {
        id: scanProcessComponent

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
                root._finishScan(proc, _exitCode, _outText, _errText, false);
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

    // Header
    StyledText {
        width: parent.width
        text: i18n.t("Quota Monitor Settings")
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Theme.fontWeightMedium
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: i18n.t("Configure how Codex, Claude, and Antigravity subscription quotas appear in the bar. The popout always displays all detected services and windows.")
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.WordWrap
    }

    // 1. Language switcher (auto follows DMS/system, manual zh_CN / en)
    SelectionSetting {
        id: languageSetting
        settingKey: "languageMode"
        label: i18n.t("Language")
        description: i18n.t("Follow DMS / system language by default, or manually switch between Simplified Chinese and English.")
        options: [
            {
                label: i18n.t("Follow DMS / System"),
                value: "auto"
            },
            {
                label: "简体中文",
                value: "zh_CN"
            },
            {
                label: "English",
                value: "en"
            }
        ]
        defaultValue: "auto"
        onValueChanged: {
            if (value && value !== root.currentLanguageMode)
                root.currentLanguageMode = value;
        }
    }

    // 2. Bar Display Mode (supports legacy modes + custom per-window mix & match)
    SelectionSetting {
        id: serviceModeSetting
        settingKey: "serviceMode"
        label: i18n.t("Bar Display Mode")
        description: i18n.t("Choose whether to auto-pick a service, pin a single service, show all services, or pick specific windows across services.")
        options: [
            {
                label: i18n.t("Auto (most urgent active)"),
                value: "auto"
            },
            {
                label: i18n.t("Custom windows (mix & match)"),
                value: "custom"
            },
            {
                label: i18n.t("All services"),
                value: "all"
            },
            {
                label: i18n.t("Codex only"),
                value: "codex"
            },
            {
                label: i18n.t("Claude only"),
                value: "claude"
            },
            {
                label: i18n.t("Antigravity only"),
                value: "antigravity"
            }
        ]
        defaultValue: "auto"
        onValueChanged: {
            if (value && value !== root.currentServiceMode)
                root.currentServiceMode = value;
        }
    }

    // 3. Custom Window Picker & Order Manager (shown when serviceMode === "custom")
    Rectangle {
        id: customPickerCard
        visible: root.currentServiceMode === "custom"
        width: parent.width
        implicitHeight: visible ? (pickerCol.implicitHeight + Theme.spacingM * 2) : 0
        radius: Theme.cornerRadiusL
        color: Theme.cardSurface
        border.width: Theme.outlineWidth
        border.color: Theme.outlineVariant

        Column {
            id: pickerCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingM

            // Picker header + action buttons
            Column {
                width: parent.width
                spacing: Theme.spacingXS

                StyledText {
                    width: parent.width
                    text: i18n.t("Bar Windows")
                    font.pixelSize: Theme.fontSizeMedium
                    font.weight: Theme.fontWeightBold
                    color: Theme.surfaceText
                }

                StyledText {
                    width: parent.width
                    text: i18n.t("Check any combination of windows across services. Every checked window is shown in the bar with no cap; unchecked or missing data will never silently fall back to another item.")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceVariantText
                    wrapMode: Text.WordWrap
                }
            }

            Flow {
                width: parent.width
                spacing: Theme.spacingS

                DButton {
                    text: root.isScanning ? i18n.t("Scanning...") : i18n.t("Scan")
                    iconName: "refresh"
                    busy: root.isScanning
                    variant: "tonal"
                    onClicked: root.scanLiveWindows()
                }

                DButton {
                    text: i18n.t("Select detected")
                    iconName: "done_all"
                    variant: "outlined"
                    enabled: root.discoveredLiveCount > 0
                    onClicked: root.selectAllDetectedWindows()
                }

                DButton {
                    text: i18n.t("Clear")
                    iconName: "clear_all"
                    variant: "outlined"
                    enabled: root.selectedWindows.length > 0
                    onClicked: root.saveSelectedWindows([])
                }
            }

            // Scan feedback status
            StyledText {
                visible: root.scanErrorRaw !== "" || root.discoveredLiveCount >= 0
                width: parent.width
                text: root.scanErrorRaw !== ""
                    ? i18n.t("Scan failed: %1", [i18n.tMessage(root.scanErrorRaw)])
                    : i18n.t("Discovered %1 live window(s)", [root.discoveredLiveCount])
                font.pixelSize: Theme.fontSizeXSmall
                color: root.scanErrorRaw !== "" ? Theme.error : Theme.surfaceVariantText
                wrapMode: Text.WordWrap
            }

            // Selected windows order section
            Rectangle {
                width: parent.width
                implicitHeight: selectedCol.implicitHeight + Theme.spacingS * 2
                radius: Theme.cornerRadiusM
                color: Theme.chipSurface
                border.width: Theme.outlineWidth
                border.color: root.selectedWindows.length === 0
                    ? Theme.withAlpha(Theme.warning, 0.45)
                    : Theme.outlineVariant

                Column {
                    id: selectedCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.spacingS
                    spacing: Theme.spacingXS

                    StyledText {
                        width: parent.width
                        text: i18n.t("Selected order (%1)", [root.selectedDescriptors.length])
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Theme.fontWeightBold
                        color: Theme.surfaceText
                    }

                    StyledText {
                        visible: root.selectedDescriptors.length === 0
                        width: parent.width
                        text: i18n.t("No windows selected yet. Check one or more windows below; the bar will stay empty until you pick at least one.")
                        font.pixelSize: Theme.fontSizeXSmall
                        color: Theme.warning
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: root.selectedDescriptors

                        Rectangle {
                            id: selectedRow
                            required property var modelData
                            required property int index

                            width: parent.width
                            implicitHeight: Math.max(34, selectedRowContent.implicitHeight + Theme.spacingXS * 2)
                            radius: Theme.cornerRadiusS
                            color: Theme.cardSurface
                            border.width: Theme.outlineWidth
                            border.color: Theme.outlineVariant

                            Item {
                                id: selectedRowContent
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: Theme.spacingS
                                anchors.rightMargin: Theme.spacingXS
                                implicitHeight: Math.max(selInfoRow.implicitHeight, selActionRow.implicitHeight)

                                Row {
                                    id: selInfoRow
                                    anchors.left: parent.left
                                    anchors.right: selActionRow.left
                                    anchors.rightMargin: Theme.spacingXS
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Theme.spacingXS

                                    StyledText {
                                        id: selIndexText
                                        text: (selectedRow.index + 1) + "."
                                        font.pixelSize: Theme.fontSizeXSmall
                                        font.family: Theme.monoFontFamily
                                        color: Theme.surfaceVariantText
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    QuotaServiceLogo {
                                        serviceId: selectedRow.modelData.serviceId
                                        size: 15
                                        serviceStatus: selectedRow.modelData.isAvailable
                                            ? selectedRow.modelData.liveStatus
                                            : (selectedRow.modelData.liveStatus === "inactive" ? "inactive" : "unavailable")
                                        fallbackColor: root.serviceAccentColor(selectedRow.modelData.serviceId)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    StyledText {
                                        text: selectedRow.modelData.serviceName + " · " + selectedRow.modelData.displayName
                                        width: Math.max(
                                            0,
                                            selInfoRow.width - selIndexText.implicitWidth - 15 - Theme.spacingXS * 3
                                                - (selStatusText.visible ? selStatusText.implicitWidth : 0)
                                        )
                                        elide: Text.ElideMiddle
                                        maximumLineCount: 1
                                        font.pixelSize: Theme.fontSizeSmall
                                        font.weight: Theme.fontWeightMedium
                                        color: Theme.surfaceText
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    StyledText {
                                        id: selStatusText
                                        text: selectedRow.modelData.isAvailable
                                            ? logic.formatPercentCompact(selectedRow.modelData.remainingPercent)
                                            : "--"
                                        font.pixelSize: Theme.fontSizeXSmall
                                        font.family: Theme.monoFontFamily
                                        color: {
                                            if (!selectedRow.modelData.isAvailable || selectedRow.modelData.liveStatus === "inactive")
                                                return Theme.surfaceVariantText;
                                            if (selectedRow.modelData.liveStatus === "stale")
                                                return Theme.warning;
                                            return Theme.primary;
                                        }
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                Row {
                                    id: selActionRow
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    DIconButton {
                                        iconName: "arrow_upward"
                                        size: "s"
                                        widthMode: "narrow"
                                        iconSize: Theme.iconSizeSmall
                                        enabled: selectedRow.index > 0
                                        tooltipText: i18n.t("Move up")
                                        onClicked: root.moveSelectedWindow(selectedRow.index, -1)
                                    }

                                    DIconButton {
                                        iconName: "arrow_downward"
                                        size: "s"
                                        widthMode: "narrow"
                                        iconSize: Theme.iconSizeSmall
                                        enabled: selectedRow.index < root.selectedDescriptors.length - 1
                                        tooltipText: i18n.t("Move down")
                                        onClicked: root.moveSelectedWindow(selectedRow.index, 1)
                                    }

                                    DIconButton {
                                        iconName: "close"
                                        size: "s"
                                        widthMode: "narrow"
                                        iconSize: Theme.iconSizeSmall
                                        tooltipText: i18n.t("Remove")
                                        onClicked: root.removeSelectedWindow(selectedRow.modelData.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Available windows grouped by Service -> Model Group
            Repeater {
                model: root.windowCatalog.services

                Rectangle {
                    id: serviceSection
                    required property var modelData

                    readonly property color svcAccent: root.serviceAccentColor(modelData.serviceId)

                    width: parent.width
                    implicitHeight: svcSectionCol.implicitHeight + Theme.spacingS * 2
                    radius: Theme.cornerRadiusM
                    color: Theme.chipSurface
                    border.width: Theme.outlineWidth
                    border.color: Theme.outlineVariant

                    Column {
                        id: svcSectionCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Theme.spacingS
                        spacing: Theme.spacingS

                        // Service header with real SVG logo
                        Item {
                            width: parent.width
                            implicitHeight: Math.max(svcHeaderRow.implicitHeight, svcStatusBadge.implicitHeight)
                            height: implicitHeight

                            Row {
                                id: svcHeaderRow
                                anchors.left: parent.left
                                anchors.right: svcStatusBadge.left
                                anchors.rightMargin: Theme.spacingS
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Theme.spacingS

                                QuotaServiceLogo {
                                    serviceId: serviceSection.modelData.serviceId
                                    size: 18
                                    serviceStatus: serviceSection.modelData.detected ? serviceSection.modelData.status : "unavailable"
                                    fallbackColor: serviceSection.svcAccent
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Column {
                                    width: Math.max(0, svcHeaderRow.width - 18 - Theme.spacingS)
                                    spacing: 1
                                    anchors.verticalCenter: parent.verticalCenter

                                    StyledText {
                                        width: parent.width
                                        text: serviceSection.modelData.serviceName
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.weight: Theme.fontWeightBold
                                        color: Theme.surfaceText
                                        elide: serviceSection.modelData.isAntigravityAccount ? Text.ElideMiddle : Text.ElideRight
                                        maximumLineCount: 1
                                    }

                                    StyledText {
                                        visible: Boolean(serviceSection.modelData.isAntigravityAccount)
                                        width: parent.width
                                        text: "Antigravity"
                                        font.pixelSize: Theme.fontSizeXSmall
                                        color: Theme.surfaceVariantText
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                    }
                                }
                            }

                            Rectangle {
                                id: svcStatusBadge
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                radius: height / 2
                                color: root.serviceStatusBg(
                                    serviceSection.modelData.detected,
                                    serviceSection.modelData.status
                                )
                                implicitWidth: svcBadgeText.implicitWidth + Theme.spacingS * 1.5
                                implicitHeight: svcBadgeText.implicitHeight + 4

                                StyledText {
                                    id: svcBadgeText
                                    anchors.centerIn: parent
                                    text: serviceSection.modelData.detected
                                        ? logic.statusLabel(
                                            serviceSection.modelData.status,
                                            i18n.effectiveLocale,
                                            serviceSection.modelData.hasWindows
                                        )
                                        : i18n.t("No data")
                                    font.pixelSize: Theme.fontSizeXSmall
                                    font.weight: Theme.fontWeightMedium
                                    color: root.serviceStatusFg(
                                        serviceSection.modelData.detected,
                                        serviceSection.modelData.status
                                    )
                                }
                            }
                        }

                        // Optional account sources (e.g. Antigravity Hub, T3 Code)
                        Flow {
                            visible: Boolean(serviceSection.modelData.hasSources)
                            width: parent.width
                            spacing: Theme.spacingXS

                            Repeater {
                                model: logic.toArray(serviceSection.modelData.sources)

                                Rectangle {
                                    id: settingsSourceChip
                                    required property string modelData

                                    readonly property bool isHub: logic.isHubAccountSource(modelData)

                                    radius: Theme.cornerRadiusXS
                                    color: isHub
                                        ? Theme.withAlpha(serviceSection.svcAccent, 0.16)
                                        : Theme.cardSurface
                                    border.width: isHub ? 0 : Theme.outlineWidth
                                    border.color: Theme.outlineVariant
                                    implicitWidth: Math.min(svcSectionCol.width, settingsSourceChipText.implicitWidth + 10)
                                    implicitHeight: settingsSourceChipText.implicitHeight + 4

                                    StyledText {
                                        id: settingsSourceChipText
                                        anchors.centerIn: parent
                                        width: Math.min(implicitWidth, Math.max(0, svcSectionCol.width - 10))
                                        text: logic.accountSourceLabel(settingsSourceChip.modelData, i18n.effectiveLocale)
                                        font.pixelSize: Theme.fontSizeXSmall
                                        font.weight: Theme.fontWeightMedium
                                        color: settingsSourceChip.isHub ? serviceSection.svcAccent : Theme.surfaceVariantText
                                        elide: Text.ElideRight
                                        maximumLineCount: 1
                                    }
                                }
                            }
                        }

                        // Model groups inside this service
                        Repeater {
                            model: serviceSection.modelData.modelGroups

                            Column {
                                id: mgCol
                                required property var modelData

                                width: parent.width
                                spacing: Theme.spacingXS

                                StyledText {
                                    visible: mgCol.modelData.showHeader
                                    width: parent.width
                                    text: mgCol.modelData.groupName
                                    font.pixelSize: Theme.fontSizeXSmall
                                    font.weight: Theme.fontWeightBold
                                    color: Theme.surfaceVariantText
                                }

                                Repeater {
                                    model: mgCol.modelData.windows

                                    StyledButton {
                                        id: winCheckRow
                                        required property var modelData

                                        readonly property bool isChecked: modelData.selected

                                        width: parent.width
                                        implicitHeight: Math.max(38, winCheckContent.implicitHeight + Theme.spacingXS * 2)
                                        radius: Theme.cornerRadiusS
                                        color: isChecked
                                            ? Theme.withAlpha(serviceSection.svcAccent, 0.14)
                                            : Theme.cardSurface
                                        border.width: Theme.outlineWidth
                                        border.color: isChecked
                                            ? Theme.withAlpha(serviceSection.svcAccent, 0.55)
                                            : Theme.outlineVariant
                                        checkable: true
                                        checked: isChecked
                                        Accessible.role: Accessible.CheckBox
                                        Accessible.name: modelData.serviceName + " " + modelData.displayName
                                        onClicked: root.toggleWindow(modelData.id)

                                        Item {
                                            id: winCheckContent
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            anchors.margins: Theme.spacingS
                                            implicitHeight: Math.max(leftCheckRow.implicitHeight, rightMetaRow.implicitHeight)

                                            Row {
                                                id: leftCheckRow
                                                anchors.left: parent.left
                                                anchors.right: rightMetaRow.left
                                                anchors.rightMargin: Theme.spacingS
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: Theme.spacingS

                                                Rectangle {
                                                    width: 18
                                                    height: 18
                                                    radius: Theme.cornerRadiusXS
                                                    color: winCheckRow.isChecked ? serviceSection.svcAccent : "transparent"
                                                    border.width: winCheckRow.isChecked ? 0 : 1.5
                                                    border.color: Theme.surfaceVariantText
                                                    anchors.verticalCenter: parent.verticalCenter

                                                    DIcon {
                                                        anchors.centerIn: parent
                                                        visible: winCheckRow.isChecked
                                                        name: "check"
                                                        size: 13
                                                        color: Theme.onPrimary
                                                    }
                                                }

                                                Column {
                                                    width: Math.max(0, leftCheckRow.width - 18 - Theme.spacingS)
                                                    spacing: 1
                                                    anchors.verticalCenter: parent.verticalCenter

                                                    Row {
                                                        id: winCheckNameRow
                                                        width: parent.width
                                                        spacing: Theme.spacingXS

                                                        StyledText {
                                                            text: winCheckRow.modelData.displayName
                                                            width: Math.min(
                                                                implicitWidth,
                                                                Math.max(
                                                                    0,
                                                                    winCheckNameRow.width
                                                                        - (rawTagBadge.visible ? (rawTagBadge.implicitWidth + Theme.spacingXS) : 0)
                                                                        - (newWindowBadge.visible ? (newWindowBadge.implicitWidth + Theme.spacingXS) : 0)
                                                                )
                                                            )
                                                            font.pixelSize: Theme.fontSizeSmall
                                                            font.weight: Theme.fontWeightMedium
                                                            color: Theme.surfaceText
                                                            elide: Text.ElideRight
                                                            maximumLineCount: 1
                                                            anchors.verticalCenter: parent.verticalCenter
                                                        }

                                                        Rectangle {
                                                            id: rawTagBadge
                                                            visible: winCheckRow.modelData.rawTag !== ""
                                                            radius: Theme.cornerRadiusXS
                                                            color: Theme.chipSurface
                                                            implicitWidth: rawTagLbl.implicitWidth + 8
                                                            implicitHeight: rawTagLbl.implicitHeight + 2
                                                            anchors.verticalCenter: parent.verticalCenter

                                                            StyledText {
                                                                id: rawTagLbl
                                                                anchors.centerIn: parent
                                                                text: winCheckRow.modelData.rawTag
                                                                font.pixelSize: Theme.fontSizeXSmall
                                                                font.family: Theme.monoFontFamily
                                                                color: Theme.surfaceVariantText
                                                            }
                                                        }

                                                        Rectangle {
                                                            id: newWindowBadge
                                                            visible: winCheckRow.modelData.isDiscovered && !winCheckRow.modelData.isPreset
                                                            radius: Theme.cornerRadiusXS
                                                            color: Theme.withAlpha(Theme.info, 0.16)
                                                            implicitWidth: newBadgeLbl.implicitWidth + 8
                                                            implicitHeight: newBadgeLbl.implicitHeight + 2
                                                            anchors.verticalCenter: parent.verticalCenter

                                                            StyledText {
                                                                id: newBadgeLbl
                                                                anchors.centerIn: parent
                                                                text: i18n.t("New")
                                                                font.pixelSize: Theme.fontSizeXSmall
                                                                font.weight: Theme.fontWeightMedium
                                                                color: Theme.info
                                                            }
                                                        }
                                                    }
                                                }
                                            }

                                            Row {
                                                id: rightMetaRow
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                spacing: Theme.spacingXS

                                                StyledText {
                                                    text: winCheckRow.modelData.isAvailable
                                                        ? logic.formatPercentCompact(winCheckRow.modelData.remainingPercent)
                                                        : i18n.t("No data")
                                                    font.pixelSize: Theme.fontSizeXSmall
                                                    font.family: winCheckRow.modelData.isAvailable ? Theme.monoFontFamily : Theme.fontFamily
                                                    font.weight: winCheckRow.modelData.isAvailable ? Theme.fontWeightBold : Theme.fontWeightMedium
                                                    color: {
                                                        if (!winCheckRow.modelData.isAvailable || winCheckRow.modelData.liveStatus === "inactive")
                                                            return Theme.surfaceVariantText;
                                                        if (winCheckRow.modelData.liveStatus === "stale")
                                                            return Theme.warning;
                                                        return serviceSection.svcAccent;
                                                    }
                                                    anchors.verticalCenter: parent.verticalCenter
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

    // 4. Bar window order customization
    SelectionSetting {
        settingKey: "barSortMode"
        label: i18n.t("Bar Window Order")
        description: i18n.t("Control how windows are ordered in the status bar.")
        options: [
            {
                label: i18n.t("Selection / default order"),
                value: "selection"
            },
            {
                label: i18n.t("Lowest remaining first"),
                value: "lowest"
            },
            {
                label: i18n.t("Shortest window first"),
                value: "duration"
            }
        ]
        defaultValue: "selection"
    }

    // 5. Indicator style (Bar / Ring)
    SelectionSetting {
        settingKey: "indicatorStyle"
        label: i18n.t("Indicator Style")
        description: i18n.t("Display remaining quota in the status bar as progress bars or circular ring gauges.")
        options: [
            {
                label: i18n.tCtx("indicatorStyle", "Bar"),
                value: "bar"
            },
            {
                label: i18n.tCtx("indicatorStyle", "Ring"),
                value: "ring"
            }
        ]
        defaultValue: "bar"
    }

    // 6. Compact layout toggle
    ToggleSetting {
        settingKey: "compactLayout"
        label: i18n.t("Compact Layout")
        description: i18n.t("Reduce spacing, logo size, label width, and indicator width to save horizontal space in the status bar.")
        defaultValue: false
    }

    // 7. Show text labels toggle
    ToggleSetting {
        id: showTextSetting
        settingKey: "showText"
        label: i18n.t("Show Text Labels")
        description: i18n.t("Show remaining percentage (and optional window names) alongside indicators in the bar.")
        defaultValue: true
        onValueChanged: {
            root.currentShowText = Boolean(value);
        }
    }

    // 8. Show window names toggle (useful customization for slimmer bar)
    ToggleSetting {
        visible: root.currentShowText
        settingKey: "showWindowLabel"
        label: i18n.t("Show Window Names in Bar")
        description: i18n.t("Display window or model-group names (e.g. 5h, 7d, Gem 7d, 3P 5h) next to percentages. Turn off for a slimmer bar.")
        defaultValue: true
    }

    // 9. Refresh interval slider
    SliderSetting {
        settingKey: "refreshInterval"
        label: i18n.t("Refresh Interval")
        description: i18n.t("How often to poll quota.py automatically. Right-click the bar widget or use the popout button to refresh immediately.")
        defaultValue: 60
        minimum: 30
        maximum: 300
        unit: i18n.t("s")
        startIcon: "schedule"
    }

    // 10. Antigravity background on-demand refresh toggle
    ToggleSetting {
        settingKey: "antigravityAutoRefresh"
        label: i18n.t("Antigravity Background Refresh")
        description: i18n.t("While Antigravity CLI, Hub, IDE, ACP or T3 Code is active, check the cache every 90–180 seconds and refresh expired usage via the official agy CLI (including T3 Code accounts).")
        defaultValue: true
    }
}
