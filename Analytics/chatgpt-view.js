'use strict';

let chatGPTSort = 'recent';
const chatGPTPageSize = 30;
const chatGPTFields = ['prompts', 'replies', 'promptWords', 'replyWords', 'promptTokens', 'replyTokens'];
const chatGPTNumber = new Intl.NumberFormat('en-US');

// One website-chat page for both providers: ChatGPT (chatgpt.com) and Claude (claude.ai).
function webCfg() {
    return isClaude()
        ? { data: DATA.claudeChats, name: 'Claude', prefix: 'claude:', importAction: 'importClaude', openAction: 'openClaude', open: 'Open in Claude', file: 'AI Usage - Claude chats.csv', vendor: 'Anthropic', exportHint: 'Export your data from claude.ai Settings → Privacy, then import the ZIP.' }
        : { data: DATA.chatgpt, name: 'ChatGPT', prefix: 'chatgpt:', importAction: 'importChatGPT', openAction: 'openChatGPT', open: 'Open in ChatGPT', file: 'AI Usage - ChatGPT.csv', vendor: 'OpenAI', exportHint: 'Import a newer export to refresh ChatGPT history.' };
}

function chatGPTCounts(chat, filtered = true) {
    const days = filtered ? chat.days.filter(entry => inRange(dayDate(entry.date))) : chat.days;
    const includeUndated = !filtered || (!DAYS && !DATE_FILTER);
    const counts = Object.fromEntries(chatGPTFields.map(key => [key, includeUndated ? chat.undated[key] ?? 0 : 0]));
    for (const entry of days) {
        for (const key of chatGPTFields) counts[key] += entry[key] ?? 0;
    }
    return { ...counts, tokens: counts.promptTokens + counts.replyTokens, activeDays: days.length };
}

function chatGPTRows() {
    const search = QUERY.trim().toLowerCase();
    const rows = [];
    for (const chat of webCfg().data?.chats ?? []) {
        if (search && !`${chat.title} ${chat.model ?? ''}`.toLowerCase().includes(search)) continue;
        const counts = chatGPTCounts(chat);
        if (DAYS && !DATE_FILTER && !counts.activeDays && !(chat.updatedAt && inRange(chat.updatedAt * 1000))) continue;
        if (DATE_FILTER && !counts.activeDays) continue;
        rows.push({ ...chat, counts });
    }
    const recent = (a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0);
    rows.sort((a, b) => {
        if (chatGPTSort === 'tokens') return Number(b.complete) - Number(a.complete) || b.counts.tokens - a.counts.tokens || recent(a, b);
        if (chatGPTSort === 'messages') return Number(b.complete) - Number(a.complete) || (b.counts.prompts + b.counts.replies) - (a.counts.prompts + a.counts.replies) || recent(a, b);
        return recent(a, b);
    });
    return rows;
}

function chatGPTStat(chat, key) {
    if (!chat.complete && !chat.days.length && !chat.undated.prompts && !chat.undated.replies) return '—';
    return `${chat.complete ? '' : '≥ '}${chatGPTNumber.format(chat.counts[key])}`;
}

function chatGPTView() {
    const cfg = webCfg();
    const history = cfg.data ?? { chats: [] };
    const detailed = history.chats.filter(chat => chat.complete).length;
    const rows = chatGPTRows();
    const start = Math.min(PAGE * chatGPTPageSize, rows.length ? Math.floor((rows.length - 1) / chatGPTPageSize) * chatGPTPageSize : 0);
    PAGE = start / chatGPTPageSize;
    const page = rows.slice(start, start + chatGPTPageSize);
    const stamp = Math.max(history.snapshotAt ?? 0, history.importedAt ?? 0);
    const options = [['recent', 'Most recent'], ['tokens', 'Most estimated tokens'], ['messages', 'Most messages']];
    return pageTop(`${cfg.name} chats`, `Regular ${cfg.name} website and app conversations and per-chat activity.`) + `
        ${history.error ? `<div class="banner warning">${esc(history.error)}</div>` : ''}
        <div class="chatgpt-status">
            <div><strong>${fmt(history.chats.length)} indexed · ${fmt(detailed)} with message history</strong>
                <div class="scope">${stamp ? `Snapshot updated ${date(stamp)}. ` : 'No history imported yet. '}${cfg.exportHint}</div>
            </div>
            <button class="primary" data-action="${cfg.importAction}">Import ${cfg.name} export</button>
        </div>
        <div class="filters">
            <input id="search" class="search" placeholder="Search ${cfg.name} chats" value="${esc(QUERY)}" aria-label="Search ${cfg.name} chats">
            <select id="chatgpt-sort" aria-label="Sort ${cfg.name} chats">${options.map(([value, label]) => `<option value="${value}" ${value === chatGPTSort ? 'selected' : ''}>${label}</option>`).join('')}</select>
            <span class="muted">${fmt(rows.length)} chats</span>
        </div>
        <section class="panel table-panel">
            <div class="table-wrap"><table>
                <thead><tr><th>Chat</th><th class="num">Prompts</th><th class="num">Replies</th><th class="num">Est. text tokens</th><th>Last updated</th></tr></thead>
                <tbody>${page.map(chat => `
                    <tr data-chat="${cfg.prefix}${esc(chat.id)}" tabindex="0">
                        <td><div class="chat-name">${esc(chat.title)}<small>${chat.archived ? 'Archived · ' : ''}${chat.complete ? (chat.model ? esc(model(chat.model)) : cfg.name) : 'Message history incomplete'}</small></div></td>
                        <td class="num">${chatGPTStat(chat, 'prompts')}</td>
                        <td class="num">${chatGPTStat(chat, 'replies')}</td>
                        <td class="num">${chatGPTStat(chat, 'tokens')}</td>
                        <td class="muted">${chat.updatedAt ? date(chat.updatedAt * 1000) : '—'}</td>
                    </tr>`).join('') || '<tr><td class="empty" colspan="5">No ${cfg.name} chats match this view.</td></tr>'}</tbody>
            </table></div>
        </section>
        <div class="pagination"><span>Showing ${rows.length ? start + 1 : 0}–${start + page.length} of ${fmt(rows.length)}</span>
            <div><button class="small" data-action="prev" ${start === 0 ? 'disabled' : ''}>Previous</button>
                <button class="small" data-action="next" ${start + page.length >= rows.length ? 'disabled' : ''}>Next</button></div>
        </div>
        <p class="footnote">Text tokens are a rough estimate of visible messages, using four characters per token. ${cfg.vendor} billing tokens, context reuse, reasoning, and tool usage are unavailable in this view.</p>`;
}

function renderChatGPTDetail(id) {
    const cfg = webCfg();
    const chat = cfg.data?.chats.find(row => row.id === id);
    if (!chat) return;
    const key = `${cfg.prefix}${id}`;
    const firstOpening = SELECTED !== key;
    const previousScroll = $('#modal .modal-body')?.scrollTop ?? 0;
    SELECTED = key;
    const counts = chatGPTCounts(chat);
    const row = { ...chat, counts };
    const days = chat.days.filter(entry => inRange(dayDate(entry.date))).sort((a, b) => b.date.localeCompare(a.date));
    const notes = chat.source === 'export' ? `Imported ${cfg.name} export` : 'Desktop history snapshot';
    const metrics = [
        metric('Prompts', chatGPTStat(row, 'prompts'), `${fmt(counts.promptWords)} visible words`),
        metric('Replies', chatGPTStat(row, 'replies'), `${fmt(counts.replyWords)} visible words`),
        metric('Est. prompt text tokens', chatGPTStat(row, 'promptTokens'), 'Visible prompt text'),
        metric('Est. reply text tokens', chatGPTStat(row, 'replyTokens'), 'Visible reply text'),
    ].join('');
    const body = days.map(entry => `<tr><td>${date(dayDate(entry.date))}</td><td class="num">${fmt(entry.prompts)}</td><td class="num">${fmt(entry.replies)}</td><td class="num">${fmt(entry.promptTokens + entry.replyTokens)}</td></tr>`).join('');
    const modal = $('#modal');
    modal.innerHTML = `<div class="modal-sheet">
        <div class="modal-head"><div><h2>${esc(chat.title)}</h2><p class="scope">${notes} · ${esc(rangeLabel())}${chat.model ? ` · ${esc(model(chat.model))}` : ''}</p></div>
            <div class="actions"><button class="quiet" data-action="${cfg.openAction}" data-id="${esc(id)}">${cfg.open}</button>
                <button class="close" data-action="close" aria-label="Close chat details">×</button></div>
        </div>
        <div class="modal-body">
            ${!chat.complete || chat.newerHistoryAvailable ? '<div class="banner warning">Message history is incomplete. Import a newer ${cfg.name} export for more detail.</div>' : ''}
            <div class="metrics">${metrics}</div>
            ${panel('Daily activity', 'Dates are shown in Eastern time.', `<div class="table-wrap"><table><thead><tr><th>Date</th><th class="num">Prompts</th><th class="num">Replies</th><th class="num">Est. text tokens</th></tr></thead><tbody>${body || '<tr><td class="empty" colspan="4">No dated messages in this period.</td></tr>'}</tbody></table></div>`)}
            <p class="footnote">Visible-text estimates omit hidden context, attachments, reasoning, tools, and billing. Messages without dates contribute to All time totals.</p>
        </div></div>`;
    modal.hidden = false;
    if (firstOpening) modal.querySelector('[data-action="close"]').focus();
    else modal.querySelector('.modal-body').scrollTop = previousScroll;
}

function exportChatGPTCSV() {
    const header = ['Chat', 'Conversation ID', 'Last updated (UTC)', 'Archived', 'History complete', 'Prompts', 'Replies', 'Est. prompt text tokens', 'Est. reply text tokens', 'Source'];
    const rows = chatGPTRows().map(chat => [
        chat.title, chat.id, chat.updatedAt ? new Date(chat.updatedAt * 1000).toISOString() : '', chat.archived, chat.complete,
        chatGPTStat(chat, 'prompts').replaceAll(',', ''), chatGPTStat(chat, 'replies').replaceAll(',', ''),
        chatGPTStat(chat, 'promptTokens').replaceAll(',', ''), chatGPTStat(chat, 'replyTokens').replaceAll(',', ''), chat.source,
    ]);
    const cell = value => {
        let text = String(value ?? '');
        if (/^[=+@-]/.test(text)) text = "'" + text;
        return '"' + text.replaceAll('"', '""') + '"';
    };
    native('export', { name: webCfg().file, text: [header, ...rows].map(row => row.map(cell).join(',')).join('\r\n') });
}
