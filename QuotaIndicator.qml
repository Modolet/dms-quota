import QtQuick
import qs.Common
import qs.DCommon.Widgets

Item {
    id: root

    QuotaLogic {
        id: logic
    }

    property var windowData: null
    property string serviceStatus: "ok"
    property string indicatorStyle: "bar"
    property bool showText: true
    property bool showWindowLabel: true
    property bool compactLayout: false
    property bool isVertical: false
    property real widgetThickness: 30
    property real textSize: Theme.fontSizeSmall
    property color healthyColor: Theme.primary
    property real maxLabelWidth: 64
    property bool compactStack: false

    readonly property bool isRing: indicatorStyle === "ring"
    readonly property bool isStale: serviceStatus === "stale"
    readonly property bool isInactive: serviceStatus === "inactive"
    readonly property bool isMissing: Boolean(windowData && windowData.missing)
    readonly property bool isUnavailable: serviceStatus === "unavailable" || !windowData || isMissing
    readonly property bool hasLabel: Boolean(windowData && windowData.hasLabel)
    readonly property real remainingPercent: (windowData && !isMissing) ? logic.clamp(windowData.remainingPercent, 0, 100) : 0
    readonly property real remainingRatio: isUnavailable ? 0 : (remainingPercent / 100)
    readonly property string displayLabel: {
        if (!windowData)
            return "";
        if (compactLayout)
            return windowData.compactLabel || windowData.barLabel || windowData.shortLabel || "--";
        return windowData.barLabel || windowData.shortLabel || "--";
    }
    readonly property string ringLabel: {
        if (!windowData)
            return "--";
        return windowData.ringLabel || windowData.compactLabel || windowData.shortLabel || "--";
    }
    readonly property string percentText: isUnavailable ? "--" : logic.formatPercentCompact(remainingPercent)
    readonly property bool isShortWindow: windowData ? (windowData.windowKind === "short") : true

    readonly property color meterColor: {
        if (isUnavailable)
            return Theme.onSurface_38;
        if (isInactive)
            return Theme.surfaceVariantText;
        if (remainingPercent <= 10)
            return Theme.error;
        if (remainingPercent <= 20 || isStale)
            return Theme.warning;
        return healthyColor;
    }

    readonly property color valueTextColor: {
        if (isUnavailable || isInactive)
            return Theme.surfaceVariantText;
        if (remainingPercent <= 10)
            return Theme.error;
        if (remainingPercent <= 20 || isStale)
            return Theme.warning;
        return Theme.widgetTextColor;
    }

    readonly property color trackColor: isUnavailable
        ? Theme.onSurface_12
        : Theme.withAlpha(meterColor, isInactive ? 0.2 : 0.24)

    readonly property real ringDiameter: {
        if (compactLayout)
            return Math.max(14, Math.min(isVertical ? 19 : 18, Math.round(widgetThickness - 8)));
        return Math.max(16, Math.min(isVertical ? 24 : 22, Math.round(widgetThickness - 6)));
    }
    readonly property real ringStroke: Math.max(2, Math.round(ringDiameter * (compactLayout ? 0.13 : 0.14)))
    readonly property real ringInnerFont: Math.max(6, Math.round(ringDiameter * (compactLayout ? 0.34 : 0.35)))
    readonly property real ringInnerWidth: Math.max(8, ringDiameter - ringStroke * 2 - 2)
    readonly property real compactFontSize: compactLayout
        ? Math.max(8, Math.round(textSize * 0.70))
        : Math.max(9, Math.round(textSize * 0.78))
    readonly property real verticalFontSize: compactLayout
        ? Math.max(7, Math.round(textSize * 0.68))
        : Math.max(8, Math.round(textSize * 0.74))
    readonly property real horizontalLabelMaxWidth: compactLayout
        ? Math.min(28, Math.max(20, maxLabelWidth))
        : Math.max(24, maxLabelWidth)
    readonly property real verticalContentWidth: Math.max(18, Math.round(widgetThickness - 4))
    readonly property real verticalBarWidth: compactLayout
        ? Math.max(14, Math.min(22, Math.round(widgetThickness - 8)))
        : Math.max(16, Math.min(28, Math.round(widgetThickness - 6)))

    implicitWidth: contentLoader.item ? contentLoader.item.implicitWidth : 0
    implicitHeight: contentLoader.item ? contentLoader.item.implicitHeight : 0

    Loader {
        id: contentLoader
        anchors.centerIn: parent
        sourceComponent: {
            if (root.isVertical)
                return root.isRing ? verticalRingComp : verticalBarComp;
            return root.isRing ? horizontalRingComp : horizontalBarComp;
        }
    }

    Component {
        id: horizontalBarComp

        Column {
            id: hBarCol
            spacing: root.showText ? (root.compactLayout ? 1 : 2) : 0

            Row {
                id: hBarHeader
                visible: root.showText
                spacing: root.compactLayout ? 2 : 3

                TextMetrics {
                    id: hBarLabelMetrics
                    font.pixelSize: root.compactFontSize
                    font.weight: Theme.fontWeightMedium
                    font.family: Theme.fontFamily
                    text: root.displayLabel
                }

                StyledText {
                    visible: root.showWindowLabel && root.displayLabel !== ""
                    text: root.displayLabel
                    width: Math.min(Math.ceil(hBarLabelMetrics.width) + 1, root.horizontalLabelMaxWidth)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.pixelSize: root.compactFontSize
                    font.weight: Theme.fontWeightMedium
                    color: Theme.surfaceVariantText
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    text: root.percentText
                    font.pixelSize: root.compactFontSize
                    font.family: Theme.monoFontFamily
                    font.weight: Theme.fontWeightMedium
                    color: root.valueTextColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Rectangle {
                width: {
                    if (!root.showText)
                        return root.compactLayout ? 18 : 28;
                    const minW = root.compactLayout ? 20 : 38;
                    return Math.max(minW, hBarHeader.implicitWidth);
                }
                height: {
                    if (root.showText)
                        return root.compactLayout ? 3 : 4;
                    if (root.compactLayout)
                        return root.compactStack ? 2 : 3;
                    return root.compactStack ? 3 : (root.isShortWindow ? 5 : 4);
                }
                radius: height / 2
                color: root.trackColor
                clip: true

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.round(parent.width * root.remainingRatio)
                    radius: height / 2
                    color: root.meterColor
                    opacity: (root.isStale || root.isInactive) ? 0.78 : 1.0

                    Behavior on width {
                        enabled: !Theme.reduceMotion
                        NumberAnimation {
                            duration: Theme.shortDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }
        }
    }

    Component {
        id: horizontalRingComp

        Row {
            spacing: root.compactLayout ? 2 : 4

            DRingGauge {
                width: root.ringDiameter
                height: root.ringDiameter
                implicitWidth: root.ringDiameter
                implicitHeight: root.ringDiameter
                value: root.remainingRatio
                strokeWidth: root.ringStroke
                ringColor: root.meterColor
                trackColor: root.trackColor
                opacity: (root.isStale || root.isInactive) ? 0.8 : 1.0
                anchors.verticalCenter: parent.verticalCenter

                StyledText {
                    anchors.centerIn: parent
                    width: root.ringInnerWidth
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    text: root.showWindowLabel ? root.ringLabel : (root.isUnavailable ? "--" : Math.round(root.remainingPercent))
                    font.pixelSize: root.ringInnerFont
                    font.weight: Theme.fontWeightBold
                    color: (root.isUnavailable || root.isInactive) ? Theme.surfaceVariantText : Theme.surfaceText
                }
            }

            StyledText {
                visible: root.showText && (root.compactLayout || !root.hasLabel || !root.showWindowLabel)
                text: root.percentText
                font.pixelSize: root.compactLayout ? root.compactFontSize : root.textSize
                font.family: Theme.monoFontFamily
                font.weight: Theme.fontWeightMedium
                color: root.valueTextColor
                anchors.verticalCenter: parent.verticalCenter
            }

            Column {
                visible: root.showText && !root.compactLayout && root.hasLabel && root.showWindowLabel
                spacing: 0
                anchors.verticalCenter: parent.verticalCenter

                TextMetrics {
                    id: hRingLabelMetrics
                    font.pixelSize: Math.max(8, root.compactFontSize - 1)
                    font.weight: Theme.fontWeightMedium
                    font.family: Theme.fontFamily
                    text: root.displayLabel
                }

                StyledText {
                    text: root.displayLabel
                    width: Math.min(Math.ceil(hRingLabelMetrics.width) + 1, root.horizontalLabelMaxWidth)
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.pixelSize: Math.max(8, root.compactFontSize - 1)
                    font.weight: Theme.fontWeightMedium
                    color: Theme.surfaceVariantText
                }

                StyledText {
                    text: root.percentText
                    font.pixelSize: root.compactFontSize
                    font.family: Theme.monoFontFamily
                    font.weight: Theme.fontWeightMedium
                    color: root.valueTextColor
                }
            }
        }
    }

    Component {
        id: verticalBarComp

        Column {
            spacing: root.compactLayout ? 1 : 2
            width: root.verticalContentWidth

            StyledText {
                visible: root.showText && root.showWindowLabel && root.displayLabel !== ""
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                maximumLineCount: 1
                text: root.displayLabel
                font.pixelSize: root.verticalFontSize
                font.weight: Theme.fontWeightMedium
                color: Theme.surfaceVariantText
            }

            Rectangle {
                width: root.verticalBarWidth
                height: root.compactLayout ? 3 : (root.isShortWindow ? 5 : 4)
                radius: height / 2
                color: root.trackColor
                clip: true
                anchors.horizontalCenter: parent.horizontalCenter

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.round(parent.width * root.remainingRatio)
                    radius: height / 2
                    color: root.meterColor
                    opacity: (root.isStale || root.isInactive) ? 0.78 : 1.0

                    Behavior on width {
                        enabled: !Theme.reduceMotion
                        NumberAnimation {
                            duration: Theme.shortDuration
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }

            StyledText {
                visible: root.showText
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                maximumLineCount: 1
                text: root.percentText
                font.pixelSize: root.verticalFontSize
                font.family: Theme.monoFontFamily
                font.weight: Theme.fontWeightMedium
                color: root.valueTextColor
            }
        }
    }

    Component {
        id: verticalRingComp

        Column {
            spacing: root.compactLayout ? 1 : 2
            width: root.verticalContentWidth

            DRingGauge {
                width: root.ringDiameter
                height: root.ringDiameter
                implicitWidth: root.ringDiameter
                implicitHeight: root.ringDiameter
                value: root.remainingRatio
                strokeWidth: root.ringStroke
                ringColor: root.meterColor
                trackColor: root.trackColor
                opacity: (root.isStale || root.isInactive) ? 0.8 : 1.0
                anchors.horizontalCenter: parent.horizontalCenter

                StyledText {
                    anchors.centerIn: parent
                    width: root.ringInnerWidth
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    text: root.showWindowLabel ? root.ringLabel : (root.isUnavailable ? "--" : Math.round(root.remainingPercent))
                    font.pixelSize: root.ringInnerFont
                    font.weight: Theme.fontWeightBold
                    color: (root.isUnavailable || root.isInactive) ? Theme.surfaceVariantText : Theme.surfaceText
                }
            }

            StyledText {
                visible: root.showText && !root.compactLayout && root.hasLabel && root.showWindowLabel
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                maximumLineCount: 1
                text: root.displayLabel
                font.pixelSize: root.verticalFontSize
                font.weight: Theme.fontWeightMedium
                color: Theme.surfaceVariantText
            }

            StyledText {
                visible: root.showText
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                maximumLineCount: 1
                text: root.percentText
                font.pixelSize: root.verticalFontSize
                font.family: Theme.monoFontFamily
                font.weight: Theme.fontWeightMedium
                color: root.valueTextColor
            }
        }
    }
}
