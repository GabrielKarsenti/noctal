'use strict';

let claudeChartSource = 'local';

function claudeData() {
    return DATA?.claude ?? { sessions: [], history: null, errors: [] };
}

// Claude Code's stats cache only covers activity up to its last computed date;
// session logs cover the days after it. Lifetime = history models + later log events.
function claudeLifetime() {
    const { sessions, history } = claudeData();
    const through = history?.through ?? '';
    const sums = { total: 0, input: 0, cached: 0, output: 0 };
    for (const item of history?.models ?? []) for (const key in sums) sums[key] += item[key] ?? 0;
    for (const session of sessions) {
        for (const event of session.events) {
            if (through && day(event.at) <= through) continue;
            for (const key in sums) sums[key] += event[key] ?? 0;
        }
    }
    return sums;
}

function claudeTotals() {
    const { sessions, history } = claudeData();
    const through = history?.through ?? '';
    const daily = new Map((history?.dailyTokens ?? []).map(entry => [entry.date, entry.tokens]));
    const active = new Set((history?.daily ?? []).filter(entry => entry.messages).map(entry => entry.date));
    for (const session of sessions) for (const event of session.events) {
        const key = day(event.at);
        active.add(key);
        if (through && key <= through) continue;
        daily.set(key, (daily.get(key) ?? 0) + Math.max(0, event.input - event.cached - (event.cacheWrite ?? 0)) + event.output);
    }
    let streak = 0;
    let cursor = day(Date.now());
    if (!active.has(cursor)) cursor = chartDateOffset(cursor, -1);
    while (active.has(cursor)) { streak++; cursor = chartDateOffset(cursor, -1); }
    return { peak: daily.size ? Math.max(...daily.values()) : null, streak };
}

function claudeSummary() { return DATA?.usageSummary?.claude ?? null; }

function claudePlanBox() {
    const summary = claudeSummary();
    const first = summary?.allowances?.[0];
    const expired = first?.resetsAt && first.resetsAt * 1000 <= Date.now();
    if (first && !expired) {
        return `<div class="plan-box"><strong>${esc(first.label)}</strong>
            <div class="quota-value">${fmt(first.remaining)}% <span>remaining</span></div>
            <div class="bar"><i style="width:${first.remaining}%"></i></div>
            <p>${compact(summary.today.localTokens)} tokens today on this Mac</p>
            <button data-action="official">Open official usage</button></div>`;
    }
    return `<div class="plan-box"><strong>Claude · last 5 hours</strong>
        <div class="quota-value">${compact(summary?.rolling?.fiveHour)} <span>tokens</span></div>
        <p>${compact(summary?.today?.localTokens)} tokens today on this Mac</p>
        <button data-action="official">Open official usage</button></div>`;
}

function claudeLimitsPanel() {
    const summary = claudeSummary();
    const today = summary?.today;
    const rows = (summary?.allowances ?? []).map(allowanceLine).join('');
    return `<section class="panel allowance-panel">
        <div class="panel-head"><h2>Limits</h2>${summary?.plan ? `<span class="plan-tag">${esc(summary.plan)}</span>` : '<span class="plan-tag">Claude</span>'}</div>
        ${rows || `<p class="subtitle">5-hour and weekly limits unavailable${summary?.limitsError ? `: ${esc(summary.limitsError)}` : '.'}</p>`}
        ${summary?.limitsError && rows ? `<p class="scope">${esc(summary.limitsError)}</p>` : ''}
        <div class="daily-reading">
            <div><span>Used today on this Mac</span><strong title="${fmt(today?.localTokens)} tokens">${compact(today?.localTokens)} <small>tokens</small></strong></div>
            <div><span>Chats today</span><strong>${fmt(today?.activeChats)} <small>chats · ${fmt(today?.responses)} responses</small></strong></div>
            <div><span>Last 5 hours</span><strong>${compact(summary?.rolling?.fiveHour)} <small>tokens</small></strong></div>
            <div><span>Last 7 days</span><strong>${compact(summary?.rolling?.week)} <small>tokens</small></strong></div>
            ${rows ? '<p class="scope">“Left” figures are estimates: this window’s usage on this Mac, scaled by the share remaining.</p>' : ''}
        </div>
        <button class="inline-link" data-action="official">Open official usage</button>
    </section>`;
}

function claudeHistoryPanel() {
    const { history, sessions } = claudeData();
    const life = claudeLifetime();
    const todayEvents = sessions.flatMap(session => session.events).filter(event => day(event.at) === day(Date.now()));
    return `<section class="panel allowance-panel">
        <div class="panel-head"><h2>Lifetime</h2><span class="plan-tag">Claude</span></div>
        <div class="allowance-line">
            <div class="allowance-label"><span>All recorded tokens</span><strong>${compact(life.total)}</strong></div>
            <div class="allowance-meter" aria-hidden="true"><i style="width:${life.input + life.output ? 100 * life.cached / (life.input + life.output) : 0}%"></i></div>
            <div class="allowance-caption"><span>${pct(life.cached, life.input)} of input from cache</span><span>${compact(life.output)} output</span></div>
        </div>
        <div class="daily-reading">
            <div><span>Used today on this Mac</span><strong title="${fmt(total(todayEvents, 'total'))} tokens">${compact(total(todayEvents, 'total'))} <small>tokens</small></strong></div>
            <div><span>Sessions (lifetime)</span><strong>${fmt((history?.sessions ?? 0) + sessions.filter(s => !history?.through || day(s.created_at * 1000) > history.through).length)}</strong></div>
            <div><span>Messages (lifetime)</span><strong>${history?.messages == null ? '—' : compact(history.messages)}${history?.messages == null ? '' : '+'}</strong></div>
            ${history?.firstSession ? `<p class="scope">Using Claude Code since ${date(Date.parse(history.firstSession))}</p>` : ''}
        </div>
        <button class="inline-link" data-action="official">Open official usage</button>
    </section>`;
}

function claudeOverview(stats) {
    const { history } = claudeData();
    const isHistory = claudeChartSource === 'history';
    const reports = (history?.dailyTokens ?? []).map(entry => ({ startDate: entry.date, tokens: entry.tokens })).filter(entry => inRange(dayDate(entry.startDate)));
    const saved = chartSource;
    chartSource = isHistory ? 'account' : 'local';
    const series = chartSeries(stats.events, reports);
    chartSource = saved;
    const valid = series.buckets.filter(bucket => bucket.total != null);
    const shown = isHistory ? valid.reduce((sum, bucket) => sum + bucket.total, 0) : stats.tokens;
    const tools = toolGroups(stats.tools);
    const active = stats.rows.filter(row => row.rangeEvents.length || row.rangeCalls).length;
    const top = [...stats.rows].filter(row => row.rangeEvents.length).sort((a, b) => b.rangeTokens - a.rangeTokens).slice(0, 6);
    const page = PAGE; PAGE = 0; const table = chatTable(top); PAGE = page;
    const toggle = `<div class="range chart-sources" aria-label="Usage source">${[['local', 'Local'], ['history', 'History']].map(([key, name]) => `<button type="button" data-claude-chart="${key}" class="${claudeChartSource === key ? 'active' : ''}" aria-pressed="${claudeChartSource === key}">${name}</button>`).join('')}</div>`;
    const legend = isHistory
        ? '<span class="legend-account">Input + output, excluding cache</span>'
        : '<span class="legend-cached">Cached input</span><span class="legend-input">New input</span><span class="legend-output">Output</span>';
    const life = claudeLifetime();
    return pageTop('Usage analysis', 'Track tokens, allowance, and the work behind them.') + `
        ${claudeData().error ? `<div class="banner warning">${esc(claudeData().error)}</div>` : ''}
        <div class="analysis-statline">
            ${metric('Local tokens', compact(stats.tokens), rangeLabel())}
            ${metric('Model responses', fmt(stats.events.length), `${fmt(active)} active chats`)}
            ${metric('Tool calls', fmt(stats.tools.length), `${fmt(tools.length)} distinct tools`)}
            ${metric('Input cache reuse', pct(stats.cached, stats.input), `${compact(stats.cached)} cached tokens`)}
        </div>
        <div class="analysis-main">
            <section class="panel activity-panel">
                <div class="panel-head"><div><h2>Token activity</h2><p>${isHistory ? `Claude Code stats history${history?.through ? ` through ${date(dayDate(history.through))}` : ''}` : 'Recorded on this Mac'}</p></div>${toggle}</div>
                <div class="activity-total"><strong>${valid.length ? compact(shown) : '—'}</strong><span>tokens</span><div class="chart-legend">${legend}</div></div>
                ${activityPlot(series, isHistory, isHistory ? 'No Claude Code history for this period.' : 'No recorded tokens in this period. Older Claude Code logs may have been cleaned up; try History.')}
            </section>
            ${claudeLimitsPanel()}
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
            ${panel('Account totals', 'Claude Code stats plus newer logs', `<div class="kpi-note"><span>Lifetime tokens</span><strong>${compact(life.total)}</strong></div>
                <div class="kpi-note"><span>Peak day <small>(excl. cache)</small></span><strong>${compact(claudeTotals().peak)} tokens</strong></div>
                <div class="kpi-note"><span>Current streak</span><strong>${claudeTotals().streak} days</strong></div>
                <div class="kpi-note"><span>Messages (lifetime)</span><strong>${history?.messages == null ? '—' : compact(history.messages) + '+'}</strong></div>`, '<button class="inline-link" data-view="coverage">See coverage</button>')}
        </div>`;
}

function claudeChatCount() { return DATA.claudeChats?.chats?.length ?? 0; }

function claudeCoverage() {
    const { sessions, history, errors, home } = claudeData();
    const parse = total(sessions, 'parseErrors');
    const rows = [
        ['Account totals', history?.through ? 'Local stats' : 'Unavailable', `Lifetime tokens, daily totals, and streaks from Claude Code’s own stats history${history?.through ? ` (through ${history.through})` : ''}, plus newer local logs.`],
        ['Usage limits', claudeSummary()?.allowances?.length ? 'Connected' : 'Not connected', '5-hour and weekly percentages come from Anthropic using Claude Code’s keychain sign-in (only percentages are cached). Without it the dashboard shows this Mac’s rolling 5-hour and 7-day tokens. “Left” values are proportional estimates.'],
        ['Chat histories', `${fmt(sessions.length)} chats`, `Claude Code and Claude app (Code tab) transcripts in ${home}/projects, including subagents. Claude Code deletes old transcripts after its cleanup period.`],
        ['Per-response tokens', 'Recorded', 'Input, cache reads, cache writes, and output per response. Streaming duplicates are merged by message ID. Thinking tokens are counted inside output.'],
        ['Tool analytics', 'Recorded', 'Tool calls from assistant messages. Failures come from explicit tool errors; durations run from the call to its result.'],
        ['Per-tool token cost', 'Unavailable', 'The source does not attribute model tokens or dollar charges to individual tools. No guessed allocation is presented.'],
        ['Per-chat cost', 'Unavailable', 'Claude logs record tokens, not charges. Subscription usage isn’t converted into a guessed API bill.'],
        ['Website chats', claudeChatCount() ? 'Imported' : 'Import needed', 'Regular claude.ai conversations come from imported Claude data exports (claude.ai Settings → Privacy → Export data). Counts are visible-text estimates.'],
        ['Other AI providers', 'Separate tab', 'ChatGPT and Codex usage are in the ChatGPT tab.'],
    ];
    return pageTop('Data coverage', 'Know exactly what the dashboard can—and cannot—measure.', false) + `
        <section class="panel coverage-list">${rows.map(([a, b, c]) => `<div class="coverage-row"><strong>${a}</strong><span class="pill">${esc(b)}</span><p>${esc(c)}</p></div>`).join('')}</section>
        <div class="grid-two">${panel('Local data handling', 'Your history stays on your Mac.', `<p class="subtitle">The app reads Claude’s local logs read-only and caches usage metadata, short titles, and tool names—never prompts or outputs.</p><div class="kpi-note"><span>Unreadable log lines</span><strong>${fmt(parse)}</strong></div><div class="kpi-note"><span>Unreadable session files</span><strong>${fmt(errors.length)}</strong></div>`)}
        ${panel('Freshness', 'Updated with every refresh.', `<p class="subtitle">Session logs update live while Claude works. The stats history updates when Claude Code recomputes it.</p><div class="kpi-note"><span>Last local scan</span><strong>${new Date(DATA.updatedAt).toLocaleTimeString()}</strong></div>`)}</div>`;
}

document.addEventListener('click', event => {
    const button = event.target.closest('[data-claude-chart]');
    if (!button) return;
    claudeChartSource = button.dataset.claudeChart;
    render();
});

// Shared by both tabs' overviews: website/app chats (chatgpt.com or claude.ai).
function webChatsPanel() {
    const cfg = webCfg();
    const rows = chatGPTRows();
    const all = cfg.data?.chats ?? [];
    const sum = key => rows.reduce((n, row) => n + (row.counts[key] ?? 0), 0);
    const body = all.length
        ? `<div class="kpi-note"><span>Chats active</span><strong>${fmt(rows.length)}</strong></div>
           <div class="kpi-note"><span>Prompts · replies</span><strong>${fmt(sum('prompts'))} · ${fmt(sum('replies'))}</strong></div>
           <div class="kpi-note"><span>Est. text tokens</span><strong>${compact(sum('tokens'))}</strong></div>`
        : `<p class="subtitle">No ${cfg.name} website chats imported yet.</p><button class="small" data-action="${cfg.importAction}">Import ${cfg.name} export</button>`;
    return panel('Website chats', `${cfg.name} conversations · ${rangeLabel()}`, body, `<button class="inline-link" data-view="web">All ${cfg.name} chats</button>`);
}
