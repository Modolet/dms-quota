import QtQuick
import "QuotaTranslations.js" as Catalog

QtObject {
    id: root

    readonly property int antigravityMinIntervalMs: 90000
    readonly property int antigravityMaxIntervalMs: 180000

    function nextAntigravityRefreshDelayMs(randomValue) {
        const minMs = antigravityMinIntervalMs;
        const maxMs = antigravityMaxIntervalMs;
        const r = (typeof randomValue === "number" && Number.isFinite(randomValue))
            ? clamp(randomValue, 0, 1)
            : Math.random();
        return Math.round(minMs + r * (maxMs - minMs));
    }

    function normalizeAntigravityAutoRefresh(rawValue) {
        return rawValue === undefined || rawValue === null || rawValue === true;
    }

    function clamp(value, minVal, maxVal) {
        const n = Number(value);
        if (!Number.isFinite(n))
            return minVal;
        return Math.min(maxVal, Math.max(minVal, n));
    }

    function positiveEpoch(value) {
        if (typeof value !== "number" || !Number.isFinite(value) || value <= 0)
            return null;
        return Math.floor(value);
    }

    function toArray(value) {
        if (Array.isArray(value))
            return value;
        if (!value || typeof value === "string" || typeof value !== "object")
            return [];
        const len = value.length;
        if (typeof len !== "number" || len < 0 || !Number.isFinite(len))
            return [];
        const out = [];
        for (let i = 0; i < len; i++)
            out.push(value[i]);
        return out;
    }

    function positiveInt(value) {
        if (typeof value !== "number" || !Number.isFinite(value) || value <= 0)
            return null;
        if (Math.floor(value) !== value || value >= 9007199254740992)
            return null;
        return value;
    }

    function cleanWindowLabel(value) {
        if (typeof value !== "string")
            return "";
        return value.trim();
    }

    function isAntigravityAccountServiceId(serviceId) {
        return typeof serviceId === "string" && /^antigravity-[0-9a-fA-F]{64}$/.test(serviceId);
    }

    function isAntigravityServiceId(serviceId) {
        return serviceId === "antigravity" || isAntigravityAccountServiceId(serviceId);
    }

    function serviceFamily(serviceId) {
        if (isAntigravityServiceId(serviceId))
            return "antigravity";
        return typeof serviceId === "string" ? serviceId : "";
    }

    function isUsableServiceName(serviceId, rawName) {
        if (typeof rawName !== "string")
            return false;
        const trimmed = rawName.trim();
        if (!trimmed)
            return false;
        if (isAntigravityAccountServiceId(serviceId)) {
            if (trimmed.toLowerCase() === serviceId.toLowerCase() || isAntigravityAccountServiceId(trimmed))
                return false;
        }
        return true;
    }

    function knownBucketMinutes(serviceId, label) {
        if (isAntigravityServiceId(serviceId)) {
            if (label === "gemini-5h" || label === "3p-5h")
                return 300;
            if (label === "gemini-weekly" || label === "3p-weekly")
                return 10080;
        }
        return null;
    }

    function serviceDisplayName(serviceId, locale) {
        if (serviceId === "codex")
            return "Codex";
        if (serviceId === "claude")
            return "Claude";
        if (serviceId === "antigravity")
            return "Antigravity";
        if (isAntigravityAccountServiceId(serviceId))
            return Catalog.translate("Antigravity account", locale);
        if (!serviceId)
            return Catalog.translate("Quota", locale);
        return serviceId.charAt(0).toUpperCase() + serviceId.slice(1);
    }

    function resolveServiceDisplayName(serviceId, services, locale, persistedDiscovered, knownServiceNames) {
        const svcList = toArray(services);
        for (let i = 0; i < svcList.length; i++) {
            const svc = svcList[i];
            if (svc && svc.id === serviceId && isUsableServiceName(serviceId, svc.name))
                return svc.name.trim();
        }
        if (knownServiceNames && typeof knownServiceNames === "object") {
            const mapped = knownServiceNames[serviceId];
            if (isUsableServiceName(serviceId, mapped))
                return mapped.trim();
        }
        const disc = toArray(persistedDiscovered);
        for (let d = 0; d < disc.length; d++) {
            const item = disc[d];
            if (item && item.serviceId === serviceId && isUsableServiceName(serviceId, item.serviceName))
                return item.serviceName.trim();
        }
        return serviceDisplayName(serviceId, locale);
    }

    function extractKnownServiceNames(services, existingNames) {
        const out = {};
        if (existingNames && typeof existingNames === "object") {
            for (const key in existingNames) {
                if (isUsableServiceName(key, existingNames[key]))
                    out[key] = existingNames[key].trim();
            }
        }
        const svcList = toArray(services);
        for (let i = 0; i < svcList.length; i++) {
            const svc = svcList[i];
            if (!svc || !svc.id)
                continue;
            if (isUsableServiceName(svc.id, svc.name))
                out[svc.id] = svc.name.trim();
        }
        return out;
    }

    function buildAccountBarLabels(accountPairs) {
        const list = toArray(accountPairs);
        const parsed = [];
        const localCounts = {};
        const localDomainCounts = {};

        for (let i = 0; i < list.length; i++) {
            const item = list[i];
            if (!item || !item.id)
                continue;
            const rawName = typeof item.name === "string" ? item.name.trim() : "";
            const atIdx = rawName.indexOf("@");
            if (atIdx > 0 && atIdx < rawName.length - 1) {
                const local = rawName.slice(0, atIdx);
                const domain = rawName.slice(atIdx + 1);
                const dotIdx = domain.indexOf(".");
                const domainShort = dotIdx > 0 ? domain.slice(0, dotIdx) : domain;
                const localKey = local.toLowerCase();
                const localDomainKey = (local + "@" + domainShort).toLowerCase();
                localCounts[localKey] = (localCounts[localKey] || 0) + 1;
                localDomainCounts[localDomainKey] = (localDomainCounts[localDomainKey] || 0) + 1;
                parsed.push({
                    id: item.id,
                    isEmail: true,
                    full: rawName,
                    local: local,
                    localKey: localKey,
                    localDomain: local + "@" + domainShort,
                    localDomainKey: localDomainKey
                });
            } else {
                parsed.push({
                    id: item.id,
                    isEmail: false,
                    full: rawName
                });
            }
        }

        const out = {};
        for (let j = 0; j < parsed.length; j++) {
            const p = parsed[j];
            if (!p.isEmail) {
                out[p.id] = p.full;
            } else if ((localCounts[p.localKey] || 0) <= 1) {
                out[p.id] = p.local;
            } else if ((localDomainCounts[p.localDomainKey] || 0) <= 1) {
                out[p.id] = p.localDomain;
            } else {
                out[p.id] = p.full;
            }
        }
        return out;
    }

    function serviceIconName(serviceId) {
        if (serviceId === "codex")
            return "terminal";
        if (serviceId === "claude")
            return "auto_awesome";
        if (isAntigravityServiceId(serviceId))
            return "rocket_launch";
        return "data_usage";
    }

    function serviceTieOrder(serviceId) {
        if (serviceId === "codex")
            return 0;
        if (serviceId === "claude")
            return 1;
        if (isAntigravityServiceId(serviceId))
            return 2;
        return 3;
    }

    // Stable persistent window ID:
    // - Labeled buckets: "<serviceId>:b:<label>" (independent of minutes changes or array order)
    // - Unlabeled duration windows: "<serviceId>:m<minutes>"
    function windowStableId(serviceId, label, minutes) {
        const sid = typeof serviceId === "string" && serviceId.trim().length > 0 ? serviceId.trim() : "unknown";
        const cleaned = cleanWindowLabel(label);
        if (cleaned.length > 0)
            return sid + ":b:" + cleaned;
        const mins = positiveInt(minutes);
        if (mins !== null)
            return sid + ":m" + mins;
        return sid + ":unknown";
    }

    function canonicalizeWindowId(rawId) {
        if (typeof rawId !== "string")
            return "";
        const trimmed = rawId.trim();
        if (!trimmed)
            return "";

        // Already canonical
        if (/^[a-zA-Z0-9_-]+:b:.+$/.test(trimmed))
            return trimmed;
        const mCanon = /^([a-zA-Z0-9_-]+):m(\d+)$/.exec(trimmed);
        if (mCanon) {
            const mins = Number(mCanon[2]);
            if (positiveInt(mins) !== null)
                return mCanon[1] + ":m" + mins;
        }

        // Shorthand compatibility (e.g. "codex:5h", "codex:7d", "antigravity:gemini-weekly")
        const idx = trimmed.indexOf(":");
        if (idx > 0 && idx < trimmed.length - 1) {
            const sid = trimmed.slice(0, idx);
            const rest = trimmed.slice(idx + 1);
            if (sid === "codex" || sid === "claude") {
                if (rest === "5h" || rest === "five_hour" || rest === "300")
                    return sid + ":m300";
                if (rest === "7d" || rest === "seven_day" || rest === "weekly" || rest === "10080")
                    return sid + ":m10080";
                const mNum = /^(\d+)m$/.exec(rest);
                if (mNum && positiveInt(Number(mNum[1])) !== null)
                    return sid + ":m" + Number(mNum[1]);
                const hNum = /^(\d+)h$/.exec(rest);
                if (hNum && positiveInt(Number(hNum[1])) !== null)
                    return sid + ":m" + (Number(hNum[1]) * 60);
                const dNum = /^(\d+)d$/.exec(rest);
                if (dNum && positiveInt(Number(dNum[1])) !== null)
                    return sid + ":m" + (Number(dNum[1]) * 1440);
            }
            return sid + ":b:" + rest;
        }
        return "";
    }

    function parseWindowId(rawId) {
        const id = canonicalizeWindowId(rawId);
        if (!id)
            return null;
        const bMatch = /^([a-zA-Z0-9_-]+):b:(.+)$/.exec(id);
        if (bMatch) {
            const sid = bMatch[1];
            const label = bMatch[2];
            return {
                id: id,
                serviceId: sid,
                kind: "bucket",
                label: label,
                minutes: knownBucketMinutes(sid, label)
            };
        }
        const mMatch = /^([a-zA-Z0-9_-]+):m(\d+)$/.exec(id);
        if (mMatch) {
            const mins = positiveInt(Number(mMatch[2]));
            if (mins === null)
                return null;
            return {
                id: id,
                serviceId: mMatch[1],
                kind: "duration",
                label: "",
                minutes: mins
            };
        }
        return null;
    }

    function normalizeSelectedWindowIds(rawList) {
        const arr = toArray(rawList);
        const seen = {};
        const out = [];
        for (let i = 0; i < arr.length; i++) {
            const id = canonicalizeWindowId(arr[i]);
            if (id && !seen[id]) {
                seen[id] = true;
                out.push(id);
            }
        }
        return out;
    }

    function windowModelGroup(serviceId, label) {
        const cleaned = cleanWindowLabel(label).toLowerCase();
        if (isAntigravityServiceId(serviceId)) {
            if (cleaned === "gemini" || cleaned.indexOf("gemini-") === 0 || cleaned.indexOf("gemini_") === 0)
                return "gemini";
            if (cleaned === "3p" || cleaned.indexOf("3p-") === 0 || cleaned.indexOf("3p_") === 0)
                return "3p";
            return "other";
        }
        return "default";
    }

    function modelGroupOrder(groupId) {
        if (groupId === "default")
            return 0;
        if (groupId === "gemini")
            return 1;
        if (groupId === "3p")
            return 2;
        return 3;
    }

    function modelGroupDisplayName(groupId, locale) {
        if (groupId === "gemini")
            return Catalog.translate("Gemini", locale);
        if (groupId === "3p")
            return Catalog.translate("Third-Party (3P)", locale);
        if (groupId === "other")
            return Catalog.translate("Other Buckets", locale);
        return Catalog.translate("Subscription", locale);
    }

    function modelGroupShortBadge(groupId) {
        if (groupId === "gemini")
            return "Gemini";
        if (groupId === "3p")
            return "3P";
        return "";
    }

    function windowShortLabel(minutes) {
        const mins = positiveInt(minutes);
        if (mins === null)
            return "";
        if (mins === 300)
            return "5h";
        if (mins === 10080)
            return "7d";
        if (mins % 1440 === 0)
            return (mins / 1440) + "d";
        if (mins % 60 === 0)
            return (mins / 60) + "h";
        return mins + "m";
    }

    function windowLongLabel(minutes, locale) {
        const mins = positiveInt(minutes);
        if (mins === null)
            return Catalog.translate("Quota window", locale);
        if (mins === 300)
            return Catalog.translate("5-hour window", locale);
        if (mins === 10080)
            return Catalog.translate("Weekly window", locale);
        if (mins % 1440 === 0) {
            const days = mins / 1440;
            return days === 1
                ? Catalog.translate("24-hour window", locale)
                : Catalog.translate("%1-day window", locale, [days]);
        }
        if (mins % 60 === 0) {
            const hours = mins / 60;
            return hours === 1
                ? Catalog.translate("1-hour window", locale)
                : Catalog.translate("%1-hour window", locale, [hours]);
        }
        return Catalog.translate("%1-minute window", locale, [mins]);
    }

    function windowFriendlyName(serviceId, label, minutes, locale) {
        const cleaned = cleanWindowLabel(label);
        if (isAntigravityServiceId(serviceId)) {
            if (cleaned === "gemini-5h")
                return Catalog.translate("Gemini 5-hour", locale);
            if (cleaned === "gemini-weekly")
                return Catalog.translate("Gemini Weekly", locale);
            if (cleaned === "3p-5h")
                return Catalog.translate("3P 5-hour", locale);
            if (cleaned === "3p-weekly")
                return Catalog.translate("3P Weekly", locale);
        }
        if (cleaned)
            return cleaned;
        return windowLongLabel(minutes, locale);
    }

    // Concise, model-group-distinguishing bar label (standard vs compact)
    function windowBarLabel(serviceId, label, minutes, compact) {
        const cleaned = cleanWindowLabel(label);
        if (!cleaned)
            return windowShortLabel(minutes) || "--";

        if (isAntigravityServiceId(serviceId)) {
            if (cleaned === "gemini-5h")
                return compact ? "G5h" : "Gem 5h";
            if (cleaned === "gemini-weekly")
                return compact ? "G7d" : "Gem 7d";
            if (cleaned === "3p-5h")
                return compact ? "3P5h" : "3P 5h";
            if (cleaned === "3p-weekly")
                return compact ? "3P7d" : "3P 7d";

            if (cleaned.toLowerCase().indexOf("gemini-") === 0) {
                const rest = cleaned.slice(7);
                return compact ? ("G-" + rest) : ("Gem " + rest);
            }
            if (cleaned.toLowerCase().indexOf("3p-") === 0) {
                const rest3 = cleaned.slice(3);
                return compact ? ("3P-" + rest3) : ("3P " + rest3);
            }
        }
        return cleaned;
    }

    function windowRingLabel(serviceId, label, minutes) {
        const cleaned = cleanWindowLabel(label);
        if (!cleaned) {
            const dur = windowShortLabel(minutes);
            return dur || "?";
        }
        if (isAntigravityServiceId(serviceId)) {
            if (cleaned === "gemini-5h")
                return "G5";
            if (cleaned === "gemini-weekly")
                return "G7";
            if (cleaned === "3p-5h")
                return "3P5";
            if (cleaned === "3p-weekly")
                return "3P7";
        }
        if (cleaned.length <= 3)
            return cleaned;
        const parts = cleaned.split(/[-_.\s/]+/).filter(function (part) {
            return part.length > 0;
        });
        if (parts.length >= 2)
            return (parts[0].charAt(0) + parts[1].charAt(0)).toUpperCase();
        if (parts.length === 1)
            return parts[0].slice(0, 2).toUpperCase();
        return cleaned.slice(0, 2).toUpperCase();
    }

    function windowKind(minutes) {
        const mins = positiveInt(minutes);
        if (mins === null)
            return "other";
        if (mins <= 720)
            return "short";
        if (mins >= 7200)
            return "week";
        return "other";
    }

    function antigravityPresetBuckets() {
        return [
            { label: "gemini-5h", minutes: 300 },
            { label: "gemini-weekly", minutes: 10080 },
            { label: "3p-5h", minutes: 300 },
            { label: "3p-weekly", minutes: 10080 }
        ];
    }

    function isAntigravityPresetLabel(label) {
        const cleaned = cleanWindowLabel(label);
        return cleaned === "gemini-5h"
            || cleaned === "gemini-weekly"
            || cleaned === "3p-5h"
            || cleaned === "3p-weekly";
    }

    function antigravityPresetDescriptorsForService(serviceId) {
        const sid = isAntigravityServiceId(serviceId) ? serviceId : "antigravity";
        const buckets = antigravityPresetBuckets();
        const out = [];
        for (let i = 0; i < buckets.length; i++) {
            const b = buckets[i];
            out.push({
                id: sid + ":b:" + b.label,
                serviceId: sid,
                label: b.label,
                minutes: b.minutes,
                isPreset: true
            });
        }
        return out;
    }

    function basePresetWindowDescriptors(includeGenericAntigravity) {
        const out = [
            { id: "codex:m300", serviceId: "codex", label: "", minutes: 300, isPreset: true },
            { id: "codex:m10080", serviceId: "codex", label: "", minutes: 10080, isPreset: true },
            { id: "claude:m300", serviceId: "claude", label: "", minutes: 300, isPreset: true },
            { id: "claude:m10080", serviceId: "claude", label: "", minutes: 10080, isPreset: true }
        ];
        if (includeGenericAntigravity !== false) {
            const ag = antigravityPresetDescriptorsForService("antigravity");
            for (let i = 0; i < ag.length; i++)
                out.push(ag[i]);
        }
        return out;
    }

    function presetWindowDescriptors() {
        return basePresetWindowDescriptors(true);
    }

    function normalizeWindow(raw, orderIndex, serviceId) {
        if (!raw || typeof raw !== "object")
            return null;
        const sid = typeof serviceId === "string" && serviceId.length > 0 ? serviceId : "unknown";
        const label = cleanWindowLabel(raw.label);
        const hasLabel = label.length > 0;
        const hasExplicitMinutes = raw.minutes !== null && raw.minutes !== undefined;
        let mins = null;
        if (hasExplicitMinutes) {
            mins = positiveInt(raw.minutes);
            if (mins === null)
                return null;
        } else if (!hasLabel) {
            return null;
        } else {
            mins = knownBucketMinutes(sid, label);
        }
        if (typeof raw.usedPercent !== "number" || !Number.isFinite(raw.usedPercent))
            return null;
        const usedPercent = clamp(raw.usedPercent, 0, 100);
        const remainingPercent = clamp(100 - usedPercent, 0, 100);
        const durationLabel = mins !== null ? windowShortLabel(mins) : "";
        const stableId = windowStableId(sid, label, mins);
        const modelGroup = windowModelGroup(sid, label);
        const barLabel = windowBarLabel(sid, label, mins, false);
        const compactLabel = windowBarLabel(sid, label, mins, true);
        const ringLabel = windowRingLabel(sid, label, mins);
        const idx = typeof orderIndex === "number" ? orderIndex : 0;

        return {
            id: stableId,
            key: stableId,
            serviceId: sid,
            label: label,
            hasLabel: hasLabel,
            modelGroup: modelGroup,
            modelGroupBadge: modelGroupShortBadge(modelGroup),
            minutes: mins,
            usedPercent: usedPercent,
            remainingPercent: remainingPercent,
            resetsAt: positiveEpoch(raw.resetsAt),
            durationLabel: durationLabel,
            shortLabel: barLabel,
            barLabel: barLabel,
            compactLabel: compactLabel,
            ringLabel: ringLabel,
            windowKind: windowKind(mins),
            missing: false,
            _order: idx
        };
    }

    function createPlaceholderWindow(windowId) {
        const parsed = parseWindowId(windowId);
        if (!parsed)
            return null;
        const sid = parsed.serviceId;
        const label = parsed.label;
        const mins = parsed.minutes;
        const durationLabel = mins !== null ? windowShortLabel(mins) : "";
        const modelGroup = windowModelGroup(sid, label);
        const barLabel = windowBarLabel(sid, label, mins, false);
        const compactLabel = windowBarLabel(sid, label, mins, true);
        const ringLabel = windowRingLabel(sid, label, mins);
        return {
            id: parsed.id,
            key: parsed.id,
            serviceId: sid,
            label: label,
            hasLabel: label.length > 0,
            modelGroup: modelGroup,
            modelGroupBadge: modelGroupShortBadge(modelGroup),
            minutes: mins,
            usedPercent: 100,
            remainingPercent: 0,
            resetsAt: null,
            durationLabel: durationLabel,
            shortLabel: barLabel,
            barLabel: barLabel,
            compactLabel: compactLabel,
            ringLabel: ringLabel,
            windowKind: windowKind(mins),
            missing: true,
            _order: 0
        };
    }

    function isHubAccountSource(source) {
        if (typeof source !== "string")
            return false;
        return source.trim().toLowerCase() === "antigravity hub";
    }

    function accountSourceLabel(source, locale) {
        if (typeof source !== "string")
            return "";
        const cleaned = source.trim();
        if (!cleaned)
            return "";
        if (isHubAccountSource(cleaned))
            return Catalog.translate("Antigravity Hub (recent sign-in)", locale);
        return cleaned;
    }

    function normalizeAccounts(rawAccounts) {
        const list = toArray(rawAccounts);
        const byEmail = {};
        const order = [];

        for (let i = 0; i < list.length; i++) {
            const item = list[i];
            if (!item || typeof item !== "object" || typeof item.email !== "string")
                continue;
            const email = item.email.trim();
            if (!email)
                continue;
            const emailKey = email.toLowerCase();
            if (!byEmail[emailKey]) {
                byEmail[emailKey] = {
                    email: email,
                    sources: [],
                    _sourceSeen: {},
                    hasHubSource: false
                };
                order.push(emailKey);
            }

            const entry = byEmail[emailKey];
            const rawSources = toArray(item.sources);
            for (let s = 0; s < rawSources.length; s++) {
                if (typeof rawSources[s] !== "string")
                    continue;
                const src = rawSources[s].trim();
                if (!src)
                    continue;
                const srcKey = src.toLowerCase();
                if (!entry._sourceSeen[srcKey]) {
                    entry._sourceSeen[srcKey] = true;
                    entry.sources.push(src);
                    if (isHubAccountSource(src))
                        entry.hasHubSource = true;
                }
            }
        }

        const accounts = [];
        for (let k = 0; k < order.length; k++) {
            const rec = byEmail[order[k]];
            accounts.push({
                email: rec.email,
                sources: rec.sources,
                hasHubSource: rec.hasHubSource
            });
        }
        return accounts;
    }

    function normalizeSources(rawSources) {
        const list = toArray(rawSources);
        const seen = {};
        const out = [];
        for (let i = 0; i < list.length; i++) {
            if (typeof list[i] !== "string")
                continue;
            const src = list[i].trim();
            if (!src)
                continue;
            const srcKey = src.toLowerCase();
            if (!seen[srcKey]) {
                seen[srcKey] = true;
                out.push(src);
            }
        }
        return out;
    }

    function normalizeService(raw) {
        if (!raw || typeof raw !== "object")
            return null;
        const id = typeof raw.id === "string" && raw.id.length > 0 ? raw.id : "unknown";
        const rawName = typeof raw.name === "string" ? raw.name.trim() : "";
        const name = isUsableServiceName(id, rawName) ? rawName : serviceDisplayName(id, "en");
        const status = (raw.status === "ok" || raw.status === "stale" || raw.status === "inactive" || raw.status === "unavailable")
            ? raw.status
            : "unavailable";
        const message = typeof raw.message === "string" ? raw.message : "";
        const updatedAt = positiveEpoch(raw.updatedAt);

        const rawWindows = toArray(raw.windows);
        const windows = [];
        for (let i = 0; i < rawWindows.length; i++) {
            const w = normalizeWindow(rawWindows[i], i, id);
            if (w)
                windows.push(w);
        }
        windows.sort(function (a, b) {
            const ag = modelGroupOrder(a.modelGroup);
            const bg = modelGroupOrder(b.modelGroup);
            if (ag !== bg)
                return ag - bg;
            const aHasMins = a.minutes !== null;
            const bHasMins = b.minutes !== null;
            if (aHasMins && bHasMins && a.minutes !== b.minutes)
                return a.minutes - b.minutes;
            if (aHasMins !== bHasMins)
                return aHasMins ? -1 : 1;
            if (a.label !== b.label)
                return a.label < b.label ? -1 : 1;
            return a._order - b._order;
        });

        let minRemaining = null;
        for (let j = 0; j < windows.length; j++) {
            if (minRemaining === null || windows[j].remainingPercent < minRemaining)
                minRemaining = windows[j].remainingPercent;
        }

        const accounts = normalizeAccounts(raw.accounts);
        const sources = normalizeSources(raw.sources);

        return {
            id: id,
            name: name,
            serviceFamily: serviceFamily(id),
            isAntigravityAccount: isAntigravityAccountServiceId(id),
            iconName: serviceIconName(id),
            status: status,
            message: message,
            updatedAt: updatedAt,
            windows: windows,
            hasWindows: windows.length > 0,
            accounts: accounts,
            hasAccounts: accounts.length > 0,
            sources: sources,
            hasSources: sources.length > 0,
            minRemainingPercent: minRemaining,
            synthetic: false
        };
    }

    function parsePayload(rawOutput) {
        const trimmed = typeof rawOutput === "string" ? rawOutput.trim() : "";
        if (!trimmed) {
            return {
                ok: false,
                error: "Empty output from quota.py",
                services: []
            };
        }

        let parsed = null;
        try {
            parsed = JSON.parse(trimmed);
        } catch (e) {
            const lines = trimmed.split(/\r?\n/);
            for (let i = lines.length - 1; i >= 0; i--) {
                const line = lines[i].trim();
                if (line.startsWith("{") && line.endsWith("}")) {
                    try {
                        parsed = JSON.parse(line);
                        break;
                    } catch (_) {
                        parsed = null;
                    }
                }
            }
        }

        if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.services)) {
            return {
                ok: false,
                error: "Invalid JSON payload from quota.py",
                services: []
            };
        }

        const services = [];
        for (let i = 0; i < parsed.services.length; i++) {
            const svc = normalizeService(parsed.services[i]);
            if (svc)
                services.push(svc);
        }

        return {
            ok: true,
            error: "",
            services: services
        };
    }

    function mergeTransientUpdating(prevServices, nextServices) {
        const prevList = toArray(prevServices);
        const nextList = toArray(nextServices);
        const prevById = {};
        for (let i = 0; i < prevList.length; i++) {
            prevById[prevList[i].id] = prevList[i];
        }

        let needsRetry = false;
        const merged = [];
        for (let j = 0; j < nextList.length; j++) {
            const svc = nextList[j];
            const isTransientLock = svc.status === "unavailable"
                && typeof svc.message === "string"
                && svc.message.indexOf("Updating ") === 0;
            if (isTransientLock) {
                needsRetry = true;
                const prev = prevById[svc.id];
                if (prev && prev.status !== "unavailable") {
                    merged.push(prev);
                    continue;
                }
            }
            merged.push(svc);
        }

        return {
            services: merged,
            needsRetry: needsRetry
        };
    }

    function extractDiscoveredWindows(services, existingDiscovered) {
        const byId = {};
        const order = [];
        const prev = toArray(existingDiscovered);
        for (let i = 0; i < prev.length; i++) {
            const item = prev[i];
            if (!item || typeof item !== "object")
                continue;
            const id = canonicalizeWindowId(item.id);
            if (!id || byId[id])
                continue;
            const parsed = parseWindowId(id);
            if (!parsed)
                continue;
            const entry = {
                id: id,
                serviceId: parsed.serviceId,
                label: parsed.label,
                minutes: positiveInt(item.minutes) !== null ? positiveInt(item.minutes) : parsed.minutes
            };
            if (isUsableServiceName(parsed.serviceId, item.serviceName))
                entry.serviceName = item.serviceName.trim();
            byId[id] = entry;
            order.push(id);
        }

        const svcList = toArray(services);
        for (let s = 0; s < svcList.length; s++) {
            const svc = svcList[s];
            const wins = toArray(svc && svc.windows);
            for (let w = 0; w < wins.length; w++) {
                const win = wins[w];
                if (!win || !win.id)
                    continue;
                const id = canonicalizeWindowId(win.id);
                if (!id)
                    continue;
                if (!byId[id])
                    order.push(id);
                const nextEntry = {
                    id: id,
                    serviceId: svc.id,
                    label: cleanWindowLabel(win.label),
                    minutes: positiveInt(win.minutes)
                };
                if (isUsableServiceName(svc.id, svc.name))
                    nextEntry.serviceName = svc.name.trim();
                byId[id] = nextEntry;
            }
        }

        const result = [];
        for (let k = 0; k < order.length; k++)
            result.push(byId[order[k]]);
        return result;
    }

    function findLegacyAntigravityMatch(parsedWindow, services) {
        if (!parsedWindow || parsedWindow.serviceId !== "antigravity")
            return null;
        const svcList = toArray(services);
        const accountSvcs = [];
        for (let i = 0; i < svcList.length; i++) {
            const svc = svcList[i];
            if (!svc || !svc.id)
                continue;
            if (svc.id === "antigravity")
                return null;
            if (isAntigravityAccountServiceId(svc.id))
                accountSvcs.push(svc);
        }
        if (accountSvcs.length === 0)
            return null;

        const matching = [];
        for (let j = 0; j < accountSvcs.length; j++) {
            const acct = accountSvcs[j];
            const wins = toArray(acct.windows);
            for (let w = 0; w < wins.length; w++) {
                const win = wins[w];
                const sameBucket = parsedWindow.kind === "bucket"
                    && cleanWindowLabel(win.label) === parsedWindow.label;
                const sameDuration = parsedWindow.kind === "duration"
                    && !win.hasLabel
                    && win.minutes === parsedWindow.minutes;
                if (sameBucket || sameDuration) {
                    matching.push({ service: acct, window: win });
                    break;
                }
            }
        }
        if (matching.length === 1)
            return matching[0];
        if (matching.length > 1) {
            const matchingSvcs = [];
            for (let m = 0; m < matching.length; m++)
                matchingSvcs.push(matching[m].service);
            const bestSvc = pickDefaultService(matchingSvcs);
            for (let k = 0; k < matching.length; k++) {
                if (bestSvc && matching[k].service.id === bestSvc.id)
                    return matching[k];
            }
            return matching[0];
        }

        const bestFallback = pickDefaultService(accountSvcs);
        return bestFallback ? { service: bestFallback, window: null } : null;
    }

    // Build structured service -> model groups -> window items for the Settings picker
    function buildWindowCatalog(services, persistedDiscovered, selectedIds, locale, knownServiceNames) {
        const svcList = toArray(services);
        const svcMap = {};
        const liveAccountServiceIds = [];
        let hasLegacyAntigravityLive = false;

        for (let s = 0; s < svcList.length; s++) {
            const svc = svcList[s];
            if (!svc || !svc.id)
                continue;
            svcMap[svc.id] = svc;
            if (isAntigravityAccountServiceId(svc.id))
                liveAccountServiceIds.push(svc.id);
            else if (svc.id === "antigravity")
                hasLegacyAntigravityLive = true;
        }

        const hasLiveAccountServices = liveAccountServiceIds.length > 0;
        const includeGenericAntigravity = !hasLiveAccountServices || hasLegacyAntigravityLive;

        const presetList = basePresetWindowDescriptors(includeGenericAntigravity);
        for (let a = 0; a < liveAccountServiceIds.length; a++) {
            const acctPresets = antigravityPresetDescriptorsForService(liveAccountServiceIds[a]);
            for (let ap = 0; ap < acctPresets.length; ap++)
                presetList.push(acctPresets[ap]);
        }

        const presetIds = {};
        const byId = {};
        const serviceIdsOrder = ["codex", "claude"];
        const serviceSeen = { codex: true, claude: true };
        if (includeGenericAntigravity) {
            serviceIdsOrder.push("antigravity");
            serviceSeen["antigravity"] = true;
        }

        function ensureService(sid) {
            if (!serviceSeen[sid]) {
                serviceSeen[sid] = true;
                serviceIdsOrder.push(sid);
            }
        }

        // 1. Common presets (including 4 independent presets for every live Antigravity account, even with windows=[])
        for (let i = 0; i < presetList.length; i++) {
            const p = presetList[i];
            presetIds[p.id] = true;
            ensureService(p.serviceId);
            byId[p.id] = {
                id: p.id,
                serviceId: p.serviceId,
                label: p.label,
                minutes: p.minutes,
                isPreset: true,
                isDiscovered: false,
                isAvailable: false,
                liveStatus: "unavailable",
                remainingPercent: null
            };
        }

        // 2. Persisted discovered windows (skip stale generic antigravity and non-live account ghosts)
        const disc = toArray(persistedDiscovered);
        for (let d = 0; d < disc.length; d++) {
            const item = disc[d];
            if (!item || typeof item !== "object")
                continue;
            const parsed = parseWindowId(item.id);
            if (!parsed)
                continue;
            if (parsed.serviceId === "antigravity" && !includeGenericAntigravity)
                continue;
            if (isAntigravityAccountServiceId(parsed.serviceId) && !svcMap[parsed.serviceId])
                continue;
            ensureService(parsed.serviceId);
            if (!byId[parsed.id]) {
                const isKnownPreset = !!presetIds[parsed.id]
                    || (isAntigravityServiceId(parsed.serviceId) && isAntigravityPresetLabel(parsed.label));
                byId[parsed.id] = {
                    id: parsed.id,
                    serviceId: parsed.serviceId,
                    label: parsed.label,
                    minutes: positiveInt(item.minutes) !== null ? positiveInt(item.minutes) : parsed.minutes,
                    isPreset: isKnownPreset,
                    isDiscovered: !isKnownPreset,
                    isAvailable: false,
                    liveStatus: "unavailable",
                    remainingPercent: null
                };
            } else if (positiveInt(item.minutes) !== null && byId[parsed.id].minutes === null) {
                byId[parsed.id].minutes = positiveInt(item.minutes);
            }
        }

        // 3. Live windows from latest quota.py scan
        for (let s = 0; s < svcList.length; s++) {
            const svc = svcList[s];
            if (!svc || !svc.id)
                continue;
            ensureService(svc.id);
            const wins = toArray(svc.windows);
            for (let w = 0; w < wins.length; w++) {
                const win = wins[w];
                const id = canonicalizeWindowId(win.id);
                if (!id)
                    continue;
                const cleanedLbl = cleanWindowLabel(win.label);
                const isKnownPreset = !!presetIds[id]
                    || (isAntigravityServiceId(svc.id) && isAntigravityPresetLabel(cleanedLbl));
                if (!byId[id]) {
                    byId[id] = {
                        id: id,
                        serviceId: svc.id,
                        label: cleanedLbl,
                        minutes: positiveInt(win.minutes),
                        isPreset: isKnownPreset,
                        isDiscovered: !isKnownPreset,
                        isAvailable: true,
                        liveStatus: svc.status,
                        remainingPercent: win.remainingPercent
                    };
                } else {
                    byId[id].isAvailable = true;
                    byId[id].liveStatus = svc.status;
                    byId[id].remainingPercent = win.remainingPercent;
                    if (positiveInt(win.minutes) !== null)
                        byId[id].minutes = positiveInt(win.minutes);
                }
            }
        }

        // 4. Preserve selected state; keep custom non-Antigravity IDs in catalog, while legacy/removed
        //    Antigravity selections stay manageable in Selected Order without spawning duplicate or hash cards.
        const selList = normalizeSelectedWindowIds(selectedIds);
        const selSet = {};
        for (let k = 0; k < selList.length; k++) {
            const id = selList[k];
            selSet[id] = true;
            if (!byId[id]) {
                const parsed = parseWindowId(id);
                if (!parsed)
                    continue;
                if (parsed.serviceId === "antigravity" && !includeGenericAntigravity)
                    continue;
                if (isAntigravityAccountServiceId(parsed.serviceId) && !svcMap[parsed.serviceId])
                    continue;
                ensureService(parsed.serviceId);
                const isKnownPreset = isAntigravityServiceId(parsed.serviceId) && isAntigravityPresetLabel(parsed.label);
                byId[id] = {
                    id: id,
                    serviceId: parsed.serviceId,
                    label: parsed.label,
                    minutes: parsed.minutes,
                    isPreset: isKnownPreset,
                    isDiscovered: !isKnownPreset,
                    isAvailable: false,
                    liveStatus: "unavailable",
                    remainingPercent: null
                };
            }
        }

        // Assemble grouped output
        const serviceGroups = [];
        for (let si = 0; si < serviceIdsOrder.length; si++) {
            const sid = serviceIdsOrder[si];
            const itemsForSvc = [];
            for (const key in byId) {
                if (byId[key].serviceId === sid)
                    itemsForSvc.push(byId[key]);
            }
            if (itemsForSvc.length === 0)
                continue;

            const liveSvc = svcMap[sid] || null;
            const resolvedServiceName = resolveServiceDisplayName(sid, svcList, locale, persistedDiscovered, knownServiceNames);
            const isAcctSvc = isAntigravityAccountServiceId(sid);
            const svcSources = liveSvc ? toArray(liveSvc.sources) : [];

            const groupBuckets = {};
            const groupOrderList = [];
            for (let ii = 0; ii < itemsForSvc.length; ii++) {
                const it = itemsForSvc[ii];
                const mg = windowModelGroup(sid, it.label);
                if (!groupBuckets[mg]) {
                    groupBuckets[mg] = [];
                    groupOrderList.push(mg);
                }
                const durationTag = it.minutes !== null ? windowShortLabel(it.minutes) : "";
                groupBuckets[mg].push({
                    id: it.id,
                    serviceId: sid,
                    serviceFamily: serviceFamily(sid),
                    isAntigravityAccount: isAcctSvc,
                    serviceName: resolvedServiceName,
                    label: it.label,
                    minutes: it.minutes,
                    modelGroup: mg,
                    modelGroupName: modelGroupDisplayName(mg, locale),
                    modelGroupBadge: modelGroupShortBadge(mg),
                    displayName: windowFriendlyName(sid, it.label, it.minutes, locale),
                    barLabel: windowBarLabel(sid, it.label, it.minutes, false),
                    compactLabel: windowBarLabel(sid, it.label, it.minutes, true),
                    rawTag: it.label ? it.label : durationTag,
                    durationTag: durationTag,
                    isPreset: it.isPreset,
                    isDiscovered: it.isDiscovered,
                    isAvailable: it.isAvailable,
                    liveStatus: it.liveStatus,
                    remainingPercent: it.remainingPercent,
                    selected: !!selSet[it.id]
                });
            }

            groupOrderList.sort(function (a, b) {
                return modelGroupOrder(a) - modelGroupOrder(b);
            });

            const modelGroups = [];
            for (let gi = 0; gi < groupOrderList.length; gi++) {
                const mgId = groupOrderList[gi];
                const arr = groupBuckets[mgId];
                arr.sort(function (a, b) {
                    if (a.isPreset !== b.isPreset)
                        return a.isPreset ? -1 : 1;
                    const aHas = a.minutes !== null;
                    const bHas = b.minutes !== null;
                    if (aHas && bHas && a.minutes !== b.minutes)
                        return a.minutes - b.minutes;
                    if (aHas !== bHas)
                        return aHas ? -1 : 1;
                    return a.id < b.id ? -1 : (a.id > b.id ? 1 : 0);
                });
                modelGroups.push({
                    groupId: mgId,
                    groupName: modelGroupDisplayName(mgId, locale),
                    showHeader: mgId !== "default" || groupOrderList.length > 1,
                    windows: arr
                });
            }

            serviceGroups.push({
                serviceId: sid,
                serviceFamily: serviceFamily(sid),
                isAntigravityAccount: isAcctSvc,
                serviceName: resolvedServiceName,
                detected: liveSvc !== null,
                status: liveSvc ? liveSvc.status : "unavailable",
                hasWindows: liveSvc ? Boolean(liveSvc.hasWindows) : false,
                sources: svcSources,
                hasSources: svcSources.length > 0,
                modelGroups: modelGroups
            });
        }

        return {
            byId: byId,
            services: serviceGroups
        };
    }

    function describeWindowId(windowId, services, locale, persistedDiscovered, knownServiceNames) {
        const parsed = parseWindowId(windowId);
        if (!parsed) {
            return {
                id: String(windowId || ""),
                serviceId: "unknown",
                serviceFamily: "unknown",
                isAntigravityAccount: false,
                serviceName: Catalog.translate("Unrecognized service", locale),
                displayName: String(windowId || ""),
                rawTag: String(windowId || ""),
                modelGroupBadge: "",
                isAvailable: false,
                liveStatus: "unavailable",
                remainingPercent: null
            };
        }

        const svcList = toArray(services);
        let foundSvc = null;
        let foundWin = null;
        let hasLiveAccountServices = false;
        for (let s = 0; s < svcList.length; s++) {
            const svc = svcList[s];
            if (!svc || !svc.id)
                continue;
            if (isAntigravityAccountServiceId(svc.id))
                hasLiveAccountServices = true;
            if (svc.id !== parsed.serviceId)
                continue;
            foundSvc = svc;
            const wins = toArray(foundSvc.windows);
            for (let w = 0; w < wins.length; w++) {
                if (wins[w].id === parsed.id) {
                    foundWin = wins[w];
                    break;
                }
            }
        }

        let isLegacyFallback = false;
        if (!foundSvc && parsed.serviceId === "antigravity" && hasLiveAccountServices) {
            isLegacyFallback = true;
            const legacyMatch = findLegacyAntigravityMatch(parsed, svcList);
            if (legacyMatch) {
                foundSvc = legacyMatch.service;
                foundWin = legacyMatch.window;
            }
        }

        const mins = foundWin && foundWin.minutes !== null ? foundWin.minutes : parsed.minutes;
        const mg = windowModelGroup(parsed.serviceId, parsed.label);
        const svcName = isLegacyFallback
            ? Catalog.translate("Antigravity (Legacy)", locale)
            : resolveServiceDisplayName(parsed.serviceId, svcList, locale, persistedDiscovered, knownServiceNames);
        return {
            id: parsed.id,
            serviceId: parsed.serviceId,
            serviceFamily: serviceFamily(parsed.serviceId),
            isAntigravityAccount: isAntigravityAccountServiceId(parsed.serviceId),
            serviceName: svcName,
            displayName: windowFriendlyName(parsed.serviceId, parsed.label, mins, locale),
            rawTag: parsed.label ? parsed.label : windowShortLabel(mins),
            modelGroupBadge: modelGroupShortBadge(mg),
            isAvailable: foundWin !== null,
            liveStatus: foundSvc ? foundSvc.status : "unavailable",
            remainingPercent: foundWin ? foundWin.remainingPercent : null
        };
    }

    function servicePriorityRank(svc) {
        if (svc.status === "ok" && svc.hasWindows)
            return 0;
        if (svc.status === "stale" && svc.hasWindows)
            return 1;
        if (svc.status === "inactive" && svc.hasWindows)
            return 2;
        if (svc.hasWindows)
            return 3;
        if (svc.status === "ok")
            return 4;
        if (svc.status === "stale")
            return 5;
        if (svc.status === "inactive")
            return 6;
        return 7;
    }

    function pickDefaultService(services) {
        const list = toArray(services);
        if (list.length === 0)
            return null;

        let best = list[0];
        for (let i = 1; i < list.length; i++) {
            const candidate = list[i];
            const bestRank = servicePriorityRank(best);
            const candRank = servicePriorityRank(candidate);
            if (candRank !== bestRank) {
                if (candRank < bestRank)
                    best = candidate;
                continue;
            }
            if (best.hasWindows && candidate.hasWindows) {
                if (candidate.minRemainingPercent !== best.minRemainingPercent) {
                    if (candidate.minRemainingPercent < best.minRemainingPercent)
                        best = candidate;
                    continue;
                }
            }
            const bestUpd = best.updatedAt || 0;
            const candUpd = candidate.updatedAt || 0;
            if (candUpd !== bestUpd) {
                if (candUpd > bestUpd)
                    best = candidate;
                continue;
            }
            if (serviceTieOrder(candidate.id) < serviceTieOrder(best.id))
                best = candidate;
        }
        return best;
    }

    function selectBarServices(services, serviceMode) {
        const list = toArray(services);
        const mode = serviceMode || "auto";

        if (mode === "all")
            return list;

        if (mode === "antigravity") {
            const matched = [];
            for (let i = 0; i < list.length; i++) {
                if (isAntigravityServiceId(list[i].id))
                    matched.push(list[i]);
            }
            if (matched.length > 0)
                return matched;
        }

        if (mode === "codex" || mode === "claude" || mode === "antigravity") {
            for (let i = 0; i < list.length; i++) {
                if (list[i].id === mode)
                    return [list[i]];
            }
            return [{
                id: mode,
                name: serviceDisplayName(mode, "en"),
                serviceFamily: serviceFamily(mode),
                isAntigravityAccount: false,
                iconName: serviceIconName(mode),
                status: "unavailable",
                message: serviceDisplayName(mode, "en") + " quota source not detected.",
                updatedAt: null,
                windows: [],
                hasWindows: false,
                accounts: [],
                hasAccounts: false,
                sources: [],
                hasSources: false,
                minRemainingPercent: null,
                synthetic: true
            }];
        }

        const best = pickDefaultService(list);
        return best ? [best] : [];
    }

    function _attachAccountBarLabels(groups, services) {
        const svcList = toArray(services);
        const grpList = toArray(groups);
        const agSeen = {};
        const agAccountPairs = [];
        let agServiceCount = 0;

        for (let s = 0; s < svcList.length; s++) {
            const svc = svcList[s];
            if (!svc || !svc.id || !isAntigravityServiceId(svc.id))
                continue;
            if (!agSeen[svc.id]) {
                agSeen[svc.id] = true;
                agServiceCount++;
                if (isAntigravityAccountServiceId(svc.id))
                    agAccountPairs.push({ id: svc.id, name: svc.name });
            }
        }
        for (let g = 0; g < grpList.length; g++) {
            const grp = grpList[g];
            if (!grp || !grp.serviceId || !isAntigravityServiceId(grp.serviceId))
                continue;
            if (!agSeen[grp.serviceId]) {
                agSeen[grp.serviceId] = true;
                agServiceCount++;
                if (isAntigravityAccountServiceId(grp.serviceId))
                    agAccountPairs.push({ id: grp.serviceId, name: grp.serviceName });
            }
        }

        const labelMap = buildAccountBarLabels(agAccountPairs);
        const showLabels = agServiceCount >= 2;
        for (let k = 0; k < grpList.length; k++) {
            const grp = grpList[k];
            const isAcct = isAntigravityAccountServiceId(grp.serviceId);
            const barLbl = isAcct ? (labelMap[grp.serviceId] || "") : "";
            grp.serviceFamily = serviceFamily(grp.serviceId);
            grp.isAntigravityAccount = isAcct;
            grp.accountBarLabel = barLbl;
            grp.showAccountLabel = isAcct && showLabels && barLbl.length > 0;
        }
        return grpList;
    }

    function sortBarEntries(entries, barSortMode) {
        const list = toArray(entries).slice();
        const mode = barSortMode || "selection";
        if (mode === "lowest") {
            list.sort(function (a, b) {
                const aAvail = !a.missing && a.serviceStatus !== "unavailable";
                const bAvail = !b.missing && b.serviceStatus !== "unavailable";
                if (aAvail !== bAvail)
                    return aAvail ? -1 : 1;
                if (aAvail && bAvail && a.windowData.remainingPercent !== b.windowData.remainingPercent)
                    return a.windowData.remainingPercent - b.windowData.remainingPercent;
                return a._selOrder - b._selOrder;
            });
        } else if (mode === "duration") {
            list.sort(function (a, b) {
                const aMins = a.windowData ? a.windowData.minutes : null;
                const bMins = b.windowData ? b.windowData.minutes : null;
                const aHas = aMins !== null && aMins !== undefined;
                const bHas = bMins !== null && bMins !== undefined;
                if (aHas && bHas && aMins !== bMins)
                    return aMins - bMins;
                if (aHas !== bHas)
                    return aHas ? -1 : 1;
                return a._selOrder - b._selOrder;
            });
        }
        return list;
    }

    // Unified bar selection model supporting both:
    // - "custom" mode: exact user-selected windows across services, NO cap, NO silent fallback on empty/missing!
    // - Legacy modes ("auto", "all", "codex", "claude", "antigravity"): backwards-compatible service selection.
    function selectBarGroups(services, serviceMode, selectedWindows, barSortMode, knownServiceNames, locale) {
        const list = toArray(services);
        const mode = serviceMode || "auto";
        const effectiveLocale = locale || "en";

        if (mode === "custom") {
            const chosenIds = normalizeSelectedWindowIds(selectedWindows);
            if (chosenIds.length === 0) {
                return {
                    mode: "custom",
                    emptySelection: true,
                    groups: [],
                    selectedWindowIds: [],
                    pinnedWindowIds: [],
                    selectedServiceIds: [],
                    totalWindows: 0
                };
            }

            // Build lookup of live services & live windows by stableId
            const svcById = {};
            const winById = {};
            for (let s = 0; s < list.length; s++) {
                const svc = list[s];
                svcById[svc.id] = svc;
                const wins = toArray(svc.windows);
                for (let w = 0; w < wins.length; w++) {
                    winById[wins[w].id] = {
                        service: svc,
                        window: wins[w]
                    };
                }
            }

            const entries = [];
            const selectedServiceSet = {};
            const pinnedWindowSet = {};
            const pinnedWindowIds = [];
            function addPinnedWindow(wid) {
                if (wid && !pinnedWindowSet[wid]) {
                    pinnedWindowSet[wid] = true;
                    pinnedWindowIds.push(wid);
                }
            }

            for (let i = 0; i < chosenIds.length; i++) {
                const id = chosenIds[i];
                addPinnedWindow(id);
                const liveHit = winById[id];
                if (liveHit) {
                    selectedServiceSet[liveHit.service.id] = true;
                    entries.push({
                        id: id,
                        serviceId: liveHit.service.id,
                        serviceName: liveHit.service.name,
                        serviceStatus: liveHit.service.status,
                        windowData: liveHit.window,
                        missing: false,
                        _selOrder: i
                    });
                } else {
                    const parsed = parseWindowId(id);
                    const legacyHit = (parsed && parsed.serviceId === "antigravity")
                        ? findLegacyAntigravityMatch(parsed, list)
                        : null;
                    if (legacyHit && legacyHit.window) {
                        selectedServiceSet["antigravity"] = true;
                        selectedServiceSet[legacyHit.service.id] = true;
                        addPinnedWindow(legacyHit.window.id);
                        entries.push({
                            id: id,
                            serviceId: "antigravity",
                            serviceName: serviceDisplayName("antigravity", effectiveLocale),
                            serviceStatus: legacyHit.service.status,
                            windowData: legacyHit.window,
                            missing: false,
                            _selOrder: i
                        });
                        continue;
                    }

                    const placeholder = createPlaceholderWindow(id);
                    if (!placeholder)
                        continue;
                    selectedServiceSet[placeholder.serviceId] = true;
                    const parentSvc = svcById[placeholder.serviceId] || (legacyHit ? legacyHit.service : null);
                    const missingStatus = (parentSvc && parentSvc.status === "inactive")
                        ? "inactive"
                        : "unavailable";
                    const fallbackName = placeholder.serviceId === "antigravity"
                        ? serviceDisplayName("antigravity", effectiveLocale)
                        : resolveServiceDisplayName(placeholder.serviceId, list, effectiveLocale, null, knownServiceNames);
                    entries.push({
                        id: id,
                        serviceId: placeholder.serviceId,
                        serviceName: fallbackName,
                        serviceStatus: missingStatus,
                        windowData: placeholder,
                        missing: true,
                        _selOrder: i
                    });
                }
            }

            const ordered = sortBarEntries(entries, barSortMode);

            // Group consecutive entries of the same service under one real SVG logo while preserving exact order
            const groups = [];
            for (let j = 0; j < ordered.length; j++) {
                const e = ordered[j];
                const last = groups.length > 0 ? groups[groups.length - 1] : null;
                if (last && last.serviceId === e.serviceId) {
                    last.entries.push(e);
                    if (last.status === "unavailable" && e.serviceStatus !== "unavailable")
                        last.status = e.serviceStatus;
                    else if (last.status === "inactive" && (e.serviceStatus === "ok" || e.serviceStatus === "stale"))
                        last.status = e.serviceStatus;
                    else if (last.status === "ok" && e.serviceStatus === "stale")
                        last.status = "stale";
                } else {
                    groups.push({
                        key: e.serviceId + ":" + groups.length,
                        serviceId: e.serviceId,
                        serviceName: e.serviceName,
                        status: e.serviceStatus,
                        hasWindows: true,
                        entries: [e],
                        synthetic: false
                    });
                }
            }

            _attachAccountBarLabels(groups, list);

            return {
                mode: "custom",
                emptySelection: false,
                groups: groups,
                selectedWindowIds: chosenIds,
                pinnedWindowIds: pinnedWindowIds,
                selectedServiceIds: Object.keys(selectedServiceSet),
                totalWindows: ordered.length
            };
        }

        // Legacy service modes: "auto", "all", "codex", "claude", "antigravity"
        const barSvcs = selectBarServices(list, mode);
        const groups = [];
        const activeWindowIds = [];
        const activeServiceIds = [];
        let totalWindows = 0;

        for (let si = 0; si < barSvcs.length; si++) {
            const svc = barSvcs[si];
            if (!svc.synthetic)
                activeServiceIds.push(svc.id);
            const rawEntries = [];
            const wins = toArray(svc.windows);
            for (let wi = 0; wi < wins.length; wi++) {
                rawEntries.push({
                    id: wins[wi].id,
                    serviceId: svc.id,
                    serviceName: svc.name,
                    serviceStatus: svc.status,
                    windowData: wins[wi],
                    missing: false,
                    _selOrder: wi
                });
            }
            const sortedEntries = sortBarEntries(rawEntries, barSortMode);
            for (let k = 0; k < sortedEntries.length; k++)
                activeWindowIds.push(sortedEntries[k].id);
            totalWindows += sortedEntries.length;

            groups.push({
                key: svc.id + ":" + si,
                serviceId: svc.id,
                serviceName: svc.name,
                status: svc.status,
                hasWindows: sortedEntries.length > 0,
                entries: sortedEntries,
                synthetic: !!svc.synthetic
            });
        }

        _attachAccountBarLabels(groups, list);

        return {
            mode: mode,
            emptySelection: false,
            groups: groups,
            selectedWindowIds: activeWindowIds,
            pinnedWindowIds: activeWindowIds,
            selectedServiceIds: activeServiceIds,
            totalWindows: totalWindows
        };
    }

    function formatPercentCompact(percent) {
        const v = clamp(percent, 0, 100);
        return Math.round(v) + "%";
    }

    function formatPercentDetailed(percent) {
        const v = clamp(percent, 0, 100);
        const rounded = Math.round(v);
        if (Math.abs(v - rounded) < 0.05)
            return rounded + "%";
        return v.toFixed(1) + "%";
    }

    function pad2(n) {
        return n < 10 ? ("0" + n) : String(n);
    }

    function formatClockTime(epochSec, includeSeconds) {
        const ts = positiveEpoch(epochSec);
        if (!ts)
            return "";
        const d = new Date(ts * 1000);
        const base = pad2(d.getHours()) + ":" + pad2(d.getMinutes());
        return includeSeconds ? (base + ":" + pad2(d.getSeconds())) : base;
    }

    function formatAbsoluteReset(epochSec, nowSec, locale) {
        const ts = positiveEpoch(epochSec);
        if (!ts)
            return "";
        const d = new Date(ts * 1000);
        const now = new Date((nowSec || Math.floor(Date.now() / 1000)) * 1000);
        const sameDay = d.getFullYear() === now.getFullYear()
            && d.getMonth() === now.getMonth()
            && d.getDate() === now.getDate();
        const hm = pad2(d.getHours()) + ":" + pad2(d.getMinutes());
        if (sameDay)
            return hm;

        const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
        const isTomorrow = d.getFullYear() === tomorrow.getFullYear()
            && d.getMonth() === tomorrow.getMonth()
            && d.getDate() === tomorrow.getDate();
        if (isTomorrow)
            return Catalog.translate("Tomorrow %1", locale, [hm]);

        return pad2(d.getMonth() + 1) + "-" + pad2(d.getDate()) + " " + hm;
    }

    function formatDurationRemaining(resetsAtSec, nowSec, locale) {
        const ts = positiveEpoch(resetsAtSec);
        if (!ts)
            return "";
        const now = nowSec || Math.floor(Date.now() / 1000);
        const diff = Math.floor(ts - now);
        if (diff <= 0)
            return Catalog.translate("Resetting soon", locale);
        if (diff < 60)
            return Catalog.translate("<1m", locale);

        const totalMins = Math.floor(diff / 60);
        const days = Math.floor(totalMins / 1440);
        const hours = Math.floor((totalMins % 1440) / 60);
        const mins = totalMins % 60;

        if (days > 0) {
            return hours > 0
                ? Catalog.translate("%1d %2h", locale, [days, hours])
                : Catalog.translate("%1d", locale, [days]);
        }
        if (hours > 0) {
            return mins > 0
                ? Catalog.translate("%1h %2m", locale, [hours, mins])
                : Catalog.translate("%1h", locale, [hours]);
        }
        return Catalog.translate("%1m", locale, [mins]);
    }

    function formatResetSummary(resetsAtSec, nowSec, locale) {
        const ts = positiveEpoch(resetsAtSec);
        if (!ts)
            return Catalog.translate("Reset time unavailable", locale);
        const rel = formatDurationRemaining(ts, nowSec, locale);
        const abs = formatAbsoluteReset(ts, nowSec, locale);
        if (rel === Catalog.translate("Resetting soon", locale))
            return Catalog.translate("Resetting soon (%1)", locale, [abs]);
        return Catalog.translate("Resets in %1 (%2)", locale, [rel, abs]);
    }

    function formatRelativeAge(epochSec, nowSec, locale) {
        const ts = positiveEpoch(epochSec);
        if (!ts)
            return "";
        const now = nowSec || Math.floor(Date.now() / 1000);
        const diff = Math.max(0, Math.floor(now - ts));
        if (diff < 45)
            return Catalog.translate("just now", locale);
        if (diff < 3600)
            return Catalog.translate("%1m ago", locale, [Math.floor(diff / 60)]);
        if (diff < 86400)
            return Catalog.translate("%1h ago", locale, [Math.floor(diff / 3600)]);
        return Catalog.translate("%1d ago", locale, [Math.floor(diff / 86400)]);
    }

    function formatUpdatedSummary(updatedAtSec, nowSec, locale) {
        const ts = positiveEpoch(updatedAtSec);
        if (!ts)
            return Catalog.translate("Not updated yet", locale);
        return Catalog.translate("Updated %1 (%2)", locale, [
            formatRelativeAge(ts, nowSec, locale),
            formatClockTime(ts, true)
        ]);
    }

    function formatServiceUpdatedSummary(status, hasWindows, updatedAtSec, nowSec, locale) {
        if (status === "inactive") {
            if (!hasWindows)
                return "";
            const ts = positiveEpoch(updatedAtSec);
            if (!ts)
                return "";
            return formatUpdatedSummary(ts, nowSec, locale);
        }
        return formatUpdatedSummary(updatedAtSec, nowSec, locale);
    }

    function formatCheckedSummary(checkedAtSec, nowSec, locale) {
        const ts = positiveEpoch(checkedAtSec);
        if (!ts)
            return "";
        return Catalog.translate("Checked %1 (%2)", locale, [
            formatRelativeAge(ts, nowSec, locale),
            formatClockTime(ts, true)
        ]);
    }

    function statusLabel(status, locale, hasWindows) {
        if (status === "ok")
            return Catalog.translate("OK", locale);
        if (status === "stale")
            return Catalog.translate("Stale", locale);
        if (status === "inactive") {
            return hasWindows
                ? Catalog.translate("Last recorded", locale)
                : Catalog.translate("Not running", locale);
        }
        return Catalog.translate("Unavailable", locale);
    }
}
