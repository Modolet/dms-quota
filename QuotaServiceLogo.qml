import QtQuick
import qs.Common
import qs.DCommon.Widgets

Item {
    id: root

    property string serviceId: ""
    property real size: 16
    property string serviceStatus: "ok"
    property color fallbackColor: Theme.surfaceVariantText

    readonly property bool isUnavailable: serviceStatus === "unavailable"
    readonly property bool isInactive: serviceStatus === "inactive"
    readonly property bool isStale: serviceStatus === "stale"
    readonly property string logoKey: {
        if (!serviceId)
            return "";
        if (serviceId === "antigravity" || /^antigravity-[0-9a-fA-F]{64}$/.test(serviceId))
            return "antigravity";
        return serviceId;
    }
    readonly property url logoSource: logoKey ? Qt.resolvedUrl("logos/" + logoKey + ".svg") : ""
    readonly property string fallbackIconName: {
        if (logoKey === "codex")
            return "terminal";
        if (logoKey === "claude")
            return "auto_awesome";
        if (logoKey === "antigravity")
            return "rocket_launch";
        return "data_usage";
    }
    readonly property bool hasLoadedLogo: logoImage.status === Image.Ready

    implicitWidth: Math.round(size)
    implicitHeight: Math.round(size)
    width: implicitWidth
    height: implicitHeight

    Image {
        id: logoImage
        anchors.fill: parent
        source: root.logoSource
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
        asynchronous: false
        sourceSize.width: Math.max(24, Math.round(root.size * 2))
        sourceSize.height: Math.max(24, Math.round(root.size * 2))
        opacity: root.isUnavailable ? 0.48 : (root.isInactive ? 0.62 : (root.isStale ? 0.82 : 1.0))
        visible: status === Image.Ready
    }

    DIcon {
        anchors.centerIn: parent
        visible: !root.hasLoadedLogo
        name: root.fallbackIconName
        size: Math.max(12, Math.round(root.size))
        color: (root.isUnavailable || root.isInactive) ? Theme.surfaceVariantText : root.fallbackColor
        opacity: root.isUnavailable ? 0.6 : (root.isInactive ? 0.68 : (root.isStale ? 0.85 : 1.0))
    }
}
