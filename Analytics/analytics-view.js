'use strict';

let chartSource = 'local';

function resetDescription(timestamp) {
    if (!timestamp) return 'Reset time unavailable';
    if (timestamp * 1000 <= Date.now()) return 'Reset passed. Refresh to update.';
    const reset = new Date(timestamp * 1000).toLocaleString('en-US', {
        month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZone: 'America/New_York',
    });
    return `Resets ${reset} ET`;
}

// One allowance meter plus the proportional "left" estimate, shared by both tabs.
function allowanceLine(allowance) {
    const expired = allowance.resetsAt && allowance.resetsAt * 1000 <= Date.now();
    const estimate = expired || allowance.estTokensLeft == null ? ''
        : `<div class="allowance-caption allowance-estimate" title="Estimated from ${fmt(allowance.windowTokens)} tokens across ${fmt(allowance.windowChats)} chats recorded on this Mac in this window"><span>≈ ${compact(allowance.estTokensLeft)} tokens left</span><span>≈ ${fmt(allowance.estChatsLeft)} chats left</span></div>`;
    return `<div class="allowance-line">
        <div class="allowance-label"><span>${esc(allowance.label)}</span><strong>${expired ? '—' : `${fmt(allowance.remaining)}%`} <small>left</small></strong></div>
        <div class="allowance-meter" aria-hidden="true"><i style="width:${expired ? 0 : allowance.remaining}%"></i></div>
        <div class="allowance-caption"><span>${expired ? 'Awaiting refresh' : `${fmt(allowance.used)}% used`}</span><span>${resetDescription(allowance.resetsAt)}</span></div>
        ${estimate}
    </div>`;
}

function allowancePanel() {
    const summary = DATA.usageSummary;
    const today = summary?.today;
    const rows = (summary?.allowances ?? []).map(allowanceLine).join('');
    const last = today?.lastReported;
    const localLabel = summary?.day === day(Date.now()) ? 'Used today on this Mac' : `Local usage · ${summary?.day ?? '—'}`;
    const accountLabel = today?.accountTokens != null
        ? (summary?.day === day(Date.now()) ? 'Account usage today' : `Account · ${date(dayDate(summary.day))}`)
        : last ? `Account · ${date(dayDate(last.startDate))}` : 'Account daily usage';
    return `<section class="panel allowance-panel">
        <div class="panel-head"><h2>Allowance</h2>${summary?.plan ? `<span class="plan-tag">${esc(summary.plan)}</span>` : ''}</div>
        ${rows || '<p class="subtitle">Account limits unavailable</p>'}
        ${summary?.accountStale ? '<p class="scope">Last available account figures</p>' : ''}
        <div class="daily-reading">
            <div><span>${localLabel}</span><strong title="${fmt(today?.localTokens)} tokens">${compact(today?.localTokens)} <small>tokens</small></strong></div>
            <div><span>${accountLabel}</span><strong title="${fmt(today?.accountTokens ?? last?.tokens)} tokens">${compact(today?.accountTokens ?? last?.tokens)} <small>tokens</small></strong></div>
            <div><span>Chats today</span><strong>${fmt(today?.activeChats)} <small>chats · ${fmt(today?.responses)} responses</small></strong></div>
            ${last && today.accountTokens == null ? '<p class="scope">Today’s account total is pending.</p>' : ''}
            ${rows ? '<p class="scope">“Left” figures are estimates: this window’s usage on this Mac, scaled by the share remaining.</p>' : ''}
        </div>
        <button class="inline-link" data-action="official">Open official usage</button>
    </section>`;
}

function chartDateOffset(key, offset) {
    const date = new Date(`${key}T12:00:00Z`);
    date.setUTCDate(date.getUTCDate() + offset);
    return date.toISOString().slice(0, 10);
}

function chartSeries(events, reports) {
    const data = new Map();
    const account = chartSource === 'account';
    for (const event of account ? reports : events) {
        const key = account ? event.startDate : day(event.at);
        const item = data.get(key) ?? { total: 0, input: 0, cached: 0, output: 0 };
        item.total += (account ? event.tokens : event.total) ?? 0;
        item.input += event.input ?? 0;
        item.cached += event.cached ?? 0;
        item.output += event.output ?? 0;
        data.set(key, item);
    }
    let keys = [...data.keys()].sort();
    if (DATE_FILTER) keys = [DATE_FILTER];
    else if (DAYS) keys = Array.from({ length: DAYS }, (_, index) => chartDateOffset(day(Date.now()), index - DAYS + 1));
    const monthly = !DAYS && !DATE_FILTER && keys.length > 90;
    if (monthly) {
        const months = new Map();
        for (const [key, item] of data) {
            const month = key.slice(0, 7);
            const bucket = months.get(month) ?? { total: 0, input: 0, cached: 0, output: 0 };
            for (const name of ['total', 'input', 'cached', 'output']) bucket[name] += item[name];
            months.set(month, bucket);
        }
        return { monthly, buckets: [...months.keys()].sort().map(key => ({ key, ...months.get(key) })) };
    }
    return { monthly, buckets: keys.map(key => ({ key, ...data.get(key) })) };
}

function chartLabel(key, monthly, full = false) {
    return new Date(`${monthly ? `${key}-01` : key}T12:00:00Z`).toLocaleDateString('en-US', {
        month: 'short', ...(monthly || full ? { year: 'numeric' } : {}),
        ...(!monthly ? { day: 'numeric' } : {}), timeZone: 'America/New_York',
    });
}

function chartTop(peak) {
    if (peak <= 4) return 4;
    const unit = 10 ** Math.floor(Math.log10(peak / 4));
    const step = [1, 2, 2.5, 5, 10].find(value => value * unit >= peak / 4);
    return 4 * step * unit;
}

function chartSegments(bucket, account) {
    if (!bucket.total) return '';
    if (account) return '<i class="account-segment" style="height:100%"></i>';
    const cached = Math.min(bucket.input, bucket.cached);
    const fresh = Math.max(0, bucket.input - cached);
    const output = Math.max(0, bucket.output);
    const unclassified = Math.max(0, bucket.total - fresh - cached - output);
    const denominator = fresh + cached + output + unclassified;
    return [['cached-segment', cached], ['input-segment', fresh], ['output-segment', output], ['other-segment', unclassified]]
        .filter(([, count]) => count > 0)
        .map(([name, count]) => `<i class="${name}" style="height:${count / denominator * 100}%"></i>`).join('');
}

function activityPlot(series, account, emptyText) {
    const { buckets, monthly } = series;
    if (!buckets.length || (account && !buckets.some(bucket => bucket.total != null))) {
        return `<div class="empty activity-empty">${emptyText ?? (account ? 'OpenAI has no reported totals for this period.' : 'No recorded tokens in this period.')}</div>`;
    }
    const max = chartTop(Math.max(...buckets.map(bucket => bucket.total ?? 0)));
    const ticks = [max, max * .75, max * .5, max * .25, 0];
    const latest = buckets.findLast(bucket => bucket.total != null) ?? buckets.at(-1);
    const step = Math.max(1, Math.ceil((buckets.length - 1) / 5));
    const todayKey = day(Date.now());
    const columns = buckets.map((bucket, index) => {
        const isToday = !monthly && bucket.key === todayKey;
        const isPending = account && bucket.total == null;
        const value = isPending ? (isToday ? 'Awaiting report' : 'No reported total') : `${fmt(bucket.total ?? 0)} tokens`;
        const label = chartLabel(bucket.key, monthly, true);
        const detail = `${label} · ${value}`;
        const clickable = !account && !monthly;
        const height = bucket.total ? Math.max(0.9, bucket.total / max * 100) : 0;
        const attributes = `class="activity-column ${isToday ? 'current' : ''}" aria-label="${esc(detail)}" title="${esc(detail)}" data-activity-label="${esc(detail)}"`;
        const bar = `<span class="activity-bar ${isPending ? 'pending' : ''}" style="height:${height}%">${chartSegments(bucket, account)}</span>`;
        return `<div class="activity-slot">${clickable
            ? `<button type="button" ${attributes} data-day="${bucket.key}">${bar}</button>`
            : `<div ${attributes} tabindex="0">${bar}</div>`}
            ${(index % step === 0 || index === buckets.length - 1) && (index === buckets.length - 1 || buckets.length - 1 - index > step / 2)
                ? `<span class="activity-x-label">${isToday ? 'Today' : chartLabel(bucket.key, monthly)}</span>` : ''}
        </div>`;
    }).join('');
    return `<div class="activity-meta"><span>${monthly ? 'Tokens per month' : 'Tokens per day'}</span><span id="activity-readout">${chartLabel(latest.key, monthly, true)} · ${latest.total == null && account ? 'Awaiting report' : `${fmt(latest.total ?? 0)} tokens`}</span></div>
        <div class="activity-plot" role="group" aria-label="${account ? 'Account' : 'Local'} token history">
            <div class="activity-axis" aria-hidden="true">${ticks.map(value => `<span>${compact(value)}</span>`).join('')}</div>
            <div class="activity-area"><div class="activity-grid" aria-hidden="true">${ticks.map(() => '<i></i>').join('')}</div><div class="activity-columns">${columns}</div></div>
        </div>`;
}

function rankedActivity(items, denominator, type) {
    if (!items.length) return '<div class="empty">No activity in this period.</div>';
    const isTool = type === 'tool';
    return `<div class="ranked-activity ${isTool ? 'ranked-tools' : ''}">${items.slice(0, 5).map(item => {
        const count = isTool ? item.calls : item.total;
        const name = isTool ? item.name : model(item.name);
        const width = denominator ? 100 * count / denominator : 0;
        const start = isTool ? `<button class="ranked-row" data-tool="${esc(item.name)}">` : '<div class="ranked-row">';
        const end = isTool ? '</button>' : '</div>';
        return `${start}<div class="ranked-label"><span title="${esc(name)}">${esc(name)}</span><strong title="${fmt(count)}">${compact(count)}</strong></div>
            <div class="ranked-meta"><div class="ranked-meter" aria-hidden="true"><i style="width:${width}%"></i></div><small>${pct(count, denominator)}</small></div>${end}`;
    }).join('')}</div>`;
}

function activityTiming(events) {
    const hours = Array(24).fill(0);
    for (const event of events) hours[hourOf(event.at)] += event.total ?? 0;
    const max = Math.max(1, ...hours);
    return `<div class="heatmap">${hours.map((count, hour) => `<div style="background:color-mix(in srgb, var(--accent) ${Math.round(8 + 86 * count / max)}%, white)" title="${hour}:00 ET · ${fmt(count)} tokens" aria-label="${hour}:00 ET, ${fmt(count)} tokens"></div>`).join('')}</div>
        <div class="heat-labels"><span>12am</span><span>6am</span><span>12pm</span><span>6pm</span><span>11pm</span></div>`;
}

function analyticsOverview(stats) {
    const account = chartSource === 'account';
    const reported = DATA.account?.usage?.dailyUsageBuckets ?? [];
    const reports = reported.filter(bucket => inRange(dayDate(bucket.startDate)));
    const series = chartSeries(stats.events, reports);
    const valid = series.buckets.filter(bucket => bucket.total != null);
    const totalShown = account ? valid.reduce((sum, bucket) => sum + bucket.total, 0) : stats.tokens;
    const summary = DATA.account?.usage?.summary ?? {};
    const tools = toolGroups(stats.tools);
    const active = stats.rows.filter(chat => chat.rangeEvents.length || chat.rangeCalls).length;
    const rows = [...stats.rows].filter(chat => chat.rangeEvents.length).sort((a, b) => b.rangeTokens - a.rangeTokens).slice(0, 6);
    const page = PAGE;
    PAGE = 0;
    const table = chatTable(rows);
    PAGE = page;
    const toggle = `<div class="range chart-sources" aria-label="Usage source">${[['local', 'Local'], ['account', 'Account']].map(([key, name]) => `<button type="button" data-chart-source="${key}" class="${chartSource === key ? 'active' : ''}" aria-pressed="${chartSource === key}">${name}</button>`).join('')}</div>`;
    const legend = account
        ? '<span class="legend-account">Reported by OpenAI</span>'
        : '<span class="legend-cached">Cached input</span><span class="legend-input">New input</span><span class="legend-output">Output</span>';

    return pageTop('Usage analysis', 'Track tokens, allowance, and the work behind them.') + `
        <div class="analysis-statline">
            ${metric('Local tokens', compact(stats.tokens), rangeLabel())}
            ${metric('Model responses', fmt(stats.events.length), `${fmt(active)} active chats`)}
            ${metric('Tool calls', fmt(stats.tools.length), `${fmt(tools.length)} distinct tools`)}
            ${metric('Input cache reuse', pct(stats.cached, stats.input), `${compact(stats.cached)} cached tokens`)}
        </div>
        <div class="analysis-main">
            <section class="panel activity-panel">
                <div class="panel-head"><div><h2>Token activity</h2><p>${account ? 'OpenAI account history' : 'Recorded on this Mac'}</p></div>${toggle}</div>
                <div class="activity-total"><strong>${valid.length ? compact(totalShown) : '—'}</strong><span>tokens</span><div class="chart-legend">${legend}</div></div>
                ${activityPlot(series, account)}
            </section>
            ${allowancePanel()}
        </div>
        <div class="analysis-breakdowns">
            ${panel('Models by tokens', 'Share of recorded local tokens', rankedActivity(modelGroups(stats.events), stats.tokens, 'model'), '<button class="inline-link" data-view="models">All models</button>')}
            ${panel('Tools by calls', 'Share of recorded tool calls', rankedActivity(tools, stats.tools.length, 'tool'), '<button class="inline-link" data-view="tools">All tools</button>')}
            ${panel('Token composition', 'Input and output in this period', tokenBreakdown(stats))}
        </div>
        ${panel('Highest-usage chats', 'Open a chat to inspect its turns and tool calls.', table, '<button class="inline-link" data-view="chats">All chats</button>')}
        <div class="analysis-breakdowns">
            ${panel('Usage by hour', 'Recorded local tokens by time of day, Eastern time.', activityTiming(stats.events))}
            ${webChatsPanel()}
            ${panel('Account totals', 'Reported by OpenAI', `<div class="kpi-note"><span>Lifetime tokens</span><strong>${compact(summary.lifetimeTokens)}</strong></div>
                <div class="kpi-note"><span>Peak day</span><strong>${compact(summary.peakDailyTokens)} tokens</strong></div>
                <div class="kpi-note"><span>Current streak</span><strong>${summary.currentStreakDays == null ? '—' : `${summary.currentStreakDays} days`}</strong></div>`, '<button class="inline-link" data-view="coverage">See coverage</button>')}
        </div>`;
}

function updateActivityReadout(event) {
    const column = event.target.closest('[data-activity-label]');
    const readout = $('#activity-readout');
    if (column && readout) readout.textContent = column.dataset.activityLabel;
}

document.addEventListener('pointerover', updateActivityReadout);
document.addEventListener('focusin', updateActivityReadout);
