const easternDate = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/New_York', year: 'numeric', month: '2-digit', day: '2-digit',
});

function allowanceName(minutes) {
    if (minutes === 1440) return 'Daily allowance';
    if (minutes === 10080) return 'Weekly allowance';
    if (minutes > 0 && minutes % 1440 === 0) return `${minutes / 1440}-day allowance`;
    if (minutes > 0 && minutes % 60 === 0) return `${minutes / 60}-hour allowance`;
    return minutes > 0 ? `${minutes}-minute allowance` : 'Current allowance';
}

// Estimates what is left in an allowance window from the share already used and
// the tokens/chats recorded on this Mac inside that window. Proportional only:
// it assumes the rest of the window is used like the part already recorded.
export function windowEstimate(chats, windowMins, resetsAt, usedPercent, now) {
    if (!Number.isFinite(windowMins) || windowMins <= 0) return {};
    const end = Number.isFinite(resetsAt) ? resetsAt * 1000 : now;
    const start = end - windowMins * 60_000;
    let windowTokens = 0, windowChats = 0;
    for (const chat of chats) {
        if (chat.missing) continue;
        let active = false;
        for (const event of chat.events ?? []) {
            if (!Number.isFinite(event.at) || event.at < start || event.at > now) continue;
            windowTokens += event.total ?? 0;
            active = true;
        }
        if (active) windowChats++;
    }
    const used = Number(usedPercent);
    const ok = Number.isFinite(used) && used >= 1 && used < 100 && windowTokens > 0;
    const ratio = ok ? (100 - used) / used : null;
    return {
        windowTokens,
        windowChats,
        estTokensLeft: ratio == null ? (used >= 100 ? 0 : null) : Math.round(windowTokens * ratio),
        estChatsLeft: ratio == null ? (used >= 100 ? 0 : null) : Math.max(0, Math.round(windowChats * ratio)),
    };
}

function todayActivity(chats, now) {
    const day = easternDate.format(now);
    const oldestPossibleToday = now - 26 * 60 * 60 * 1000;
    const isToday = new Map();
    let localTokens = 0, responses = 0, activeChats = 0, readableChats = 0;
    for (const chat of chats) {
        if (chat.missing) continue;
        readableChats++;
        let active = false;
        for (const event of chat.events ?? []) {
            if (!Number.isFinite(event.at) || event.at < oldestPossibleToday || event.at > now) continue;
            const hour = Math.floor(event.at / 3_600_000);
            if (!isToday.has(hour)) isToday.set(hour, easternDate.format(event.at) === day);
            if (!isToday.get(hour)) continue;
            localTokens += event.total ?? 0;
            responses++;
            active = true;
        }
        if (active) activeChats++;
    }
    return { localTokens: readableChats ? localTokens : null, responses, activeChats };
}

const claudeWindows = [
    ['five_hour', '5-hour limit', 300],
    ['seven_day', 'Weekly limit', 10080],
    ['seven_day_opus', 'Weekly · Opus', 10080],
    ['seven_day_sonnet', 'Weekly · Sonnet', 10080],
];

// limits: the cached claude.ai usage response ({five_hour:{utilization,resets_at}, ...}).
export function buildClaudeSummary(limits, limitsError, sessions, now) {
    const allowances = [];
    for (const [key, label, mins] of claudeWindows) {
        const window = limits?.usage?.[key];
        if (!window || !Number.isFinite(window.utilization)) continue;
        const used = Math.min(100, Math.max(0, window.utilization));
        const reset = Date.parse(window.resets_at ?? '');
        const resetsAt = Number.isFinite(reset) ? Math.floor(reset / 1000) : null;
        allowances.push({ label, used, remaining: 100 - used, resetsAt,
            ...windowEstimate(sessions, mins, resetsAt, used, now) });
    }
    // Without live limits, still report what this Mac used in rolling windows.
    const rolling = {
        fiveHour: windowEstimate(sessions, 300, null, null, now).windowTokens ?? 0,
        week: windowEstimate(sessions, 10080, null, null, now).windowTokens ?? 0,
    };
    return {
        day: easternDate.format(now),
        generatedAt: now,
        accountUpdatedAt: limits?.updatedAt ?? null,
        accountStale: Boolean(limitsError),
        limitsError: limitsError ?? null,
        plan: limits?.plan ?? null,
        allowances,
        rolling,
        today: todayActivity(sessions, now),
    };
}

export function buildUsageSummary(account, accountError, chats, now) {
    const day = easternDate.format(now);
    const limits = account?.limits;
    const buckets = Object.values(limits?.rateLimitsByLimitId ?? {}).filter(Boolean);
    if (!buckets.length && limits?.rateLimits) buckets.push(limits.rateLimits);
    const allowances = buckets.flatMap(bucket => [bucket.primary, bucket.secondary]
        .filter(window => Number.isFinite(window?.usedPercent))
        .map(window => {
            const used = Math.min(100, Math.max(0, window.usedPercent));
            const name = bucket.limitName || (bucket.limitId !== 'codex' ? bucket.limitId : null);
            const label = allowanceName(window.windowDurationMins);
            const resetsAt = Number.isFinite(window.resetsAt) ? window.resetsAt : null;
            return {
                label: name ? `${name} · ${label}` : label,
                used,
                remaining: 100 - used,
                resetsAt,
                ...windowEstimate(chats, window.windowDurationMins, resetsAt, used, now),
            };
        }));
    const reported = (account?.usage?.dailyUsageBuckets ?? [])
        .filter(row => /^\d{4}-\d{2}-\d{2}$/.test(row.startDate) && Number.isFinite(row.tokens) && row.tokens >= 0)
        .sort((a, b) => a.startDate.localeCompare(b.startDate));
    const activity = todayActivity(chats, now);
    return {
        day,
        generatedAt: now,
        accountUpdatedAt: account?.updatedAt ?? null,
        accountStale: Boolean(accountError || limits?.error),
        plan: buckets.find(bucket => bucket.planType)?.planType ?? null,
        allowances,
        today: {
            ...activity,
            accountTokens: reported.findLast(row => row.startDate === day)?.tokens ?? null,
            lastReported: reported.findLast(row => row.startDate < day) ?? null,
        },
    };
}
