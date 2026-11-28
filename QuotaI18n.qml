import QtQuick
import qs.Common
import "QuotaTranslations.js" as Catalog

QtObject {
    id: root

    property string pluginId: "quotaMonitor"
    // "auto" | "zh_CN" | "en"
    property string languageMode: "auto"

    readonly property string dmsLocale: {
        const resolved = (typeof I18n !== "undefined" && I18n && I18n._resolvedLocale)
            ? String(I18n._resolvedLocale)
            : "";
        if (resolved)
            return resolved;
        const raw = (typeof I18n !== "undefined" && I18n && I18n._rawLocale)
            ? String(I18n._rawLocale)
            : "";
        if (raw)
            return raw;
        return Qt.locale().name || "en";
    }

    // Track DMS plugin translation reloads so bindings re-evaluate reactively
    readonly property var _dmsPluginTable: (typeof I18n !== "undefined" && I18n && I18n.pluginTranslations)
        ? (I18n.pluginTranslations[root.pluginId] || null)
        : null

    readonly property string effectiveLocale: {
        if (languageMode === "zh_CN" || languageMode === "zh")
            return "zh_CN";
        if (languageMode === "en")
            return "en";
        return Catalog.isZhLocale(dmsLocale) ? "zh_CN" : "en";
    }

    readonly property bool isZh: effectiveLocale === "zh_CN"

    function t(term, args, context) {
        const locale = root.effectiveLocale;
        const argList = Array.isArray(args) ? args : (args !== undefined && args !== null ? [args] : []);

        if (root.languageMode === "auto" && locale === "zh_CN") {
            const table = root._dmsPluginTable;
            if (table && typeof I18n !== "undefined" && I18n && typeof I18n.trFor === "function") {
                const hit = I18n.trFor(root.pluginId, term, context);
                if (hit && hit !== term)
                    return Catalog.formatArgs(hit, argList);
            }
        }
        return Catalog.translate(term, locale, argList, context);
    }

    function tCtx(context, term, args) {
        return t(term, args, context);
    }

    function tMessage(rawMsg) {
        const locale = root.effectiveLocale;
        return Catalog.translateBackendMessage(rawMsg, locale);
    }
}
