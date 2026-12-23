import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';

// Reads Claude Code / Claude desktop (Code tab) usage from ~/.claude.
// Only usage metadata, short titles, model names, and tool names are kept.

const claudeHome = process.env.CLAUDE_HOME ?? path.join(os.homedir(), '.claude');

function cleanTitle(text) {
    const line = String(text ?? '')
        .replace(/sk-[A-Za-z0-9_-]{16,}/g, '[redacted key]')
        .split('\n').map(part => part.trim()).find(Boolean) ?? '';
    return line.slice(0, 120);
}

function promptText(content) {
    if (typeof content === 'string') return content;
    if (!Array.isArray(content)) return '';
    return content.filter(block => block?.type === 'text').map(block => block.text).join('\n');
}

function toolFamily(name) {
    if (name.startsWith('mcp__')) return 'Connected app';
    if (['Bash', 'Read', 'Write', 'Edit', 'NotebookEdit', 'Glob', 'Grep'].includes(name)) return 'Workspace';
    if (['WebFetch', 'WebSearch'].includes(name)) return 'Web';
    if (['Agent', 'Task', 'Skill'].includes(name)) return 'Agent';
    return 'Built-in';
}

// Parses one Claude session log (plus optional subagent logs) into the same
// event / tool / turn shape the ChatGPT views use.
export function parseClaudeLines(lines, fallbackId) {
    const messages = new Map();
    const tools = new Map();
    const turns = [];
    let title = '', customTitle = '', cwd = '', sessionId = fallbackId, first = null, last = null, parseErrors = 0, entrypoint = '';
    for (const line of lines) {
        if (!line.trim()) continue;
        let entry;
        try { entry = JSON.parse(line); } catch { parseErrors++; continue; }
        const at = entry.timestamp ? Date.parse(entry.timestamp) : null;
        if (at) { first = Math.min(first ?? at, at); last = Math.max(last ?? at, at); }
        if (entry.sessionId && !entry.isSidechain) sessionId = entry.sessionId;
        if (entry.cwd && !cwd) cwd = entry.cwd;
        if (entry.entrypoint && !entrypoint) entrypoint = entry.entrypoint;
        if (entry.type === 'custom-title' && entry.customTitle) customTitle = cleanTitle(entry.customTitle);
        if (entry.type === 'summary' && entry.summary && !customTitle) customTitle = cleanTitle(entry.summary);
        if (entry.type === 'assistant' && entry.message?.usage) {
            const message = entry.message;
            if (message.model === '<synthetic>') continue;
            const usage = message.usage;
            const cacheRead = usage.cache_read_input_tokens ?? 0;
            const cacheWrite = usage.cache_creation_input_tokens ?? 0;
            const input = (usage.input_tokens ?? 0) + cacheRead + cacheWrite;
            const output = usage.output_tokens ?? 0;
            const reasoning = usage.output_tokens_details?.thinking_tokens ?? 0;
            // Streaming writes one line per content block with the same message id; keep the latest usage.
            const key = message.id ?? entry.uuid;
            const previous = messages.get(key);
            messages.set(key, {
                at: previous?.at ?? at, model: message.model ?? 'Unknown', turn: entry.promptId ?? null,
                input, cached: cacheRead, cacheWrite, output, reasoning, total: input + output,
                sidechain: Boolean(entry.isSidechain),
            });
            for (const block of message.content ?? []) {
                if (block?.type === 'tool_use' && block.id && !tools.has(block.id)) {
                    tools.set(block.id, { name: block.name, family: toolFamily(block.name), at, status: 'not recorded', durationMs: null, turn: entry.promptId ?? null });
                }
            }
        }
        if (entry.type === 'user' && entry.message) {
            const content = entry.message.content;
            if (Array.isArray(content)) {
                for (const block of content) {
                    if (block?.type !== 'tool_result') continue;
                    const tool = tools.get(block.tool_use_id);
                    if (!tool) continue;
                    tool.status = block.is_error ? 'failed' : 'completed';
                    if (at && tool.at) tool.durationMs = Math.max(0, at - tool.at);
                }
            }
            const text = promptText(content);
            const human = !entry.isSidechain && !entry.isMeta && text && !text.startsWith('<') && !(Array.isArray(content) && content.some(block => block?.type === 'tool_result'));
            if (human) {
                if (!title) title = cleanTitle(text);
                turns.push({ id: entry.promptId ?? entry.uuid, startedAt: at, status: 'completed', durationMs: null });
            }
        }
    }
    // Turn duration: prompt time until the last assistant message before the next prompt.
    const eventList = [...messages.values()];
    turns.sort((a, b) => (a.startedAt ?? 0) - (b.startedAt ?? 0));
    for (let index = 0; index < turns.length; index++) {
        const start = turns[index].startedAt, end = turns[index + 1]?.startedAt ?? Infinity;
        const inside = eventList.filter(event => event.at >= start && event.at < end);
        if (inside.length) turns[index].durationMs = Math.max(...inside.map(event => event.at)) - start;
        for (const event of inside) if (!event.turn) event.turn = turns[index].id;
    }
    return {
        sessionId, title: customTitle || title || 'Untitled session', cwd, entrypoint,
        first, last, parseErrors, events: eventList.filter(event => event.at), tools: [...tools.values()].filter(tool => tool.at), turns,
    };
}

function sessionFiles() {
    const projects = path.join(claudeHome, 'projects');
    if (!fs.existsSync(projects)) return [];
    const found = [];
    for (const project of fs.readdirSync(projects)) {
        const dir = path.join(projects, project);
        let names;
        try { names = fs.readdirSync(dir); } catch { continue; }
        for (const name of names) {
            if (!/^[0-9a-f-]{36}\.jsonl$/i.test(name)) continue;
            const id = name.slice(0, -6);
            const extra = [];
            const subagents = path.join(dir, id, 'subagents');
            if (fs.existsSync(subagents)) {
                for (const sub of fs.readdirSync(subagents)) if (sub.endsWith('.jsonl')) extra.push(path.join(subagents, sub));
            }
            found.push({ id, main: path.join(dir, name), extra });
        }
    }
    return found;
}

function readHistory() {
    try {
        const stats = JSON.parse(fs.readFileSync(path.join(claudeHome, 'stats-cache.json'), 'utf8'));
        const models = Object.entries(stats.modelUsage ?? {}).map(([name, usage]) => {
            const cached = usage.cacheReadInputTokens ?? 0, cacheWrite = usage.cacheCreationInputTokens ?? 0;
            const input = (usage.inputTokens ?? 0) + cached + cacheWrite, output = usage.outputTokens ?? 0;
            return { name, input, cached, cacheWrite, output, total: input + output };
        });
        return {
            through: stats.lastComputedDate ?? null,
            firstSession: stats.firstSessionDate ?? null,
            sessions: stats.totalSessions ?? null,
            messages: stats.totalMessages ?? null,
            daily: (stats.dailyActivity ?? []).map(entry => ({ date: entry.date, messages: entry.messageCount, sessions: entry.sessionCount, tools: entry.toolCallCount })),
            dailyTokens: (stats.dailyModelTokens ?? []).map(entry => ({ date: entry.date, tokens: Object.values(entry.tokensByModel ?? {}).reduce((sum, n) => sum + n, 0), byModel: entry.tokensByModel ?? {} })),
            models,
        };
    } catch {
        return null;
    }
}

export function readClaude(cache) {
    const errors = [];
    const sessions = [];
    let get, put;
    if (cache) {
        cache.exec('CREATE TABLE IF NOT EXISTS claude_files (id TEXT PRIMARY KEY, signature TEXT, version INTEGER, data TEXT);');
        get = cache.prepare('SELECT * FROM claude_files WHERE id=?');
        put = cache.prepare('INSERT OR REPLACE INTO claude_files VALUES(?,?,?,?)');
    }
    for (const file of sessionFiles()) {
        try {
            const paths = [file.main, ...file.extra];
            const signature = paths.map(p => { const s = fs.statSync(p); return `${p}:${s.size}:${s.mtimeMs}`; }).join('|');
            const old = get?.get(file.id);
            let data;
            if (old && old.signature === signature && old.version === 1) data = JSON.parse(old.data);
            else {
                const lines = paths.flatMap(p => fs.readFileSync(p, 'utf8').split('\n'));
                data = parseClaudeLines(lines, file.id);
                put?.run(file.id, signature, 1, JSON.stringify(data));
            }
            if (!data.events.length && !data.turns.length) continue;
            const latest = [...data.events].sort((a, b) => b.at - a.at)[0];
            sessions.push({
                id: data.sessionId ?? file.id, title: data.title, project: data.cwd ? path.basename(data.cwd) : '',
                source: data.entrypoint === 'claude-desktop' ? 'Claude app' : data.entrypoint ? 'Claude Code' : 'Claude',
                model: latest?.model ?? 'Unknown', created_at: Math.floor((data.first ?? 0) / 1000), updated_at: Math.floor((data.last ?? 0) / 1000),
                subagents: file.extra.length, parseErrors: data.parseErrors, events: data.events, tools: data.tools, turns: data.turns,
            });
        } catch (error) {
            errors.push({ id: file.id, message: error.message });
        }
    }
    sessions.sort((a, b) => b.updated_at - a.updated_at);
    return { home: claudeHome, sessions, history: readHistory(), errors };
}

// ---- claude.ai website chats (from the official claude.ai data export) ----
import { execFileSync } from 'node:child_process';
import { mergeChats, readSnapshot, safeTitle } from './chatgpt.mjs';

const webFields = ['prompts', 'replies', 'promptWords', 'replyWords', 'promptTokens', 'replyTokens'];
const webDate = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/New_York' });
const maxExportBytes = 512 * 1024 * 1024;

function* claudeExportFiles(file) {
    const ext = path.extname(file).toLowerCase();
    if (ext === '.json') {
        if (fs.statSync(file).size > maxExportBytes) throw new Error('This conversation file is too large to import.');
        yield fs.readFileSync(file, 'utf8');
        return;
    }
    if (ext !== '.zip') throw new Error('Choose a Claude export ZIP or conversations.json file.');
    const archive = path.resolve(file);
    const list = execFileSync('/usr/bin/unzip', ['-Z1', archive], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
    const members = list.split(/\r?\n/).filter(name => /^conversations\.json$/i.test(path.basename(name)) && /^[\w./ -]+$/.test(name));
    if (!members.length) throw new Error('This ZIP has no conversations.json. Export your data again from claude.ai Settings → Privacy.');
    for (const member of members) yield execFileSync('/usr/bin/unzip', ['-p', archive, member], { encoding: 'utf8', maxBuffer: maxExportBytes });
}

function messageText(message) {
    if (Array.isArray(message.content) && message.content.length) {
        return message.content.filter(block => block?.type === 'text' && typeof block.text === 'string').map(block => block.text).join('\n');
    }
    return typeof message.text === 'string' ? message.text : '';
}

const epoch = value => { const ms = Date.parse(value ?? ''); return Number.isFinite(ms) ? Math.floor(ms / 1000) : null; };

export function summarizeClaudeExportChat(chat) {
    const id = chat?.uuid;
    if (typeof id !== 'string' || !/^[a-f0-9-]{20,50}$/i.test(id) || !Array.isArray(chat.chat_messages)) return null;
    const days = new Map();
    const undated = Object.fromEntries(webFields.map(field => [field, 0]));
    const seen = new Set();
    for (const message of chat.chat_messages) {
        if (message?.uuid && seen.has(message.uuid)) continue;
        if (message?.uuid) seen.add(message.uuid);
        const prompt = message?.sender === 'human';
        if (!prompt && message?.sender !== 'assistant') continue;
        const body = messageText(message).trim();
        const at = epoch(message.created_at);
        const day = at ? webDate.format(at * 1000) : null;
        const counts = day ? days.get(day) ?? Object.fromEntries(webFields.map(field => [field, 0])) : undated;
        counts[prompt ? 'prompts' : 'replies']++;
        counts[prompt ? 'promptWords' : 'replyWords'] += body ? body.split(/\s+/u).length : 0;
        counts[prompt ? 'promptTokens' : 'replyTokens'] += Math.ceil(body.length / 4);
        if (day) days.set(day, counts);
    }
    return {
        id, title: safeTitle(chat.name), model: typeof chat.model === 'string' ? chat.model.slice(0, 80) : null, source: 'export', archived: false,
        updatedAt: epoch(chat.updated_at) ?? epoch(chat.created_at),
        days: [...days].map(([date, counts]) => ({ date, ...counts })), undated, complete: true,
    };
}

export function readClaudeChats(root) {
    const imported = readSnapshot(path.join(root, 'claude-imports.json'));
    return { chats: mergeChats(imported.chats), snapshotAt: null, importedAt: imported.updatedAt };
}

export function importClaude(root, files) {
    const chats = [];
    for (const file of files) {
        for (const json of claudeExportFiles(file)) {
            let data;
            try { data = JSON.parse(json); } catch { throw new Error('A selected conversation file contains invalid JSON.'); }
            const conversations = Array.isArray(data) ? data : data.conversations;
            if (!Array.isArray(conversations)) throw new Error('The selected file is missing a Claude conversation list.');
            for (const conversation of conversations) {
                const chat = summarizeClaudeExportChat(conversation);
                if (chat) chats.push(chat);
            }
        }
    }
    if (!chats.length) throw new Error('No Claude conversations were found in the selected files.');
    const file = path.join(root, 'claude-imports.json');
    const merged = mergeChats(readSnapshot(file).chats, chats);
    const temporary = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, JSON.stringify({ updatedAt: Date.now(), chats: merged }), { mode: 0o600 });
    fs.renameSync(temporary, file);
    return { count: new Set(chats.map(chat => chat.id)).size };
}

// ---- Claude plan limits (5-hour and weekly) ----
// Uses the sign-in Claude Code already keeps in the login keychain to ask
// Anthropic for the same figures Claude's /usage screen shows. The token stays
// in memory for this one request and is sent only to api.anthropic.com; only
// the percentages and reset times are cached (claude-limits.json).
// macOS may ask once to allow keychain access ("Always Allow" stops repeats).
const usageEndpoint = 'https://api.anthropic.com/api/oauth/usage';

function claudeSignIn() {
    let raw;
    try {
        raw = execFileSync('/usr/bin/security', ['find-generic-password', '-s', 'Claude Code-credentials', '-w'],
            { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    } catch { throw new Error('Claude sign-in not found in the keychain, or access was denied. Sign in to Claude Code and refresh.'); }
    let oauth;
    try { oauth = JSON.parse(raw)?.claudeAiOauth; } catch {}
    if (!oauth?.accessToken) throw new Error('Claude Code is signed out. Run “claude” in Terminal, then /login, and refresh.');
    if (oauth.expiresAt && oauth.expiresAt < Date.now()) throw new Error('Claude sign-in has expired. Run “claude” in Terminal once to renew it, then refresh.');
    return { token: oauth.accessToken, plan: oauth.subscriptionType ?? null };
}

export async function readClaudeLimits(root, { signIn = claudeSignIn, fetchImpl = fetch, timeoutMs = 15000 } = {}) {
    const file = path.join(root, 'claude-limits.json');
    try {
        const { token, plan } = signIn();
        const response = await fetchImpl(usageEndpoint, {
            headers: { Authorization: `Bearer ${token}`, 'anthropic-beta': 'oauth-2025-04-20', 'Content-Type': 'application/json' },
            signal: AbortSignal.timeout(timeoutMs),
        });
        if (!response.ok) throw new Error(response.status === 401 || response.status === 403
            ? 'Claude sign-in was rejected. Open Claude Code once to renew it, then refresh.'
            : `Claude usage service returned ${response.status}.`);
        const body = await response.json();
        const usage = {};
        for (const [key, window] of Object.entries(body ?? {})) {
            if (window && Number.isFinite(window.utilization)) usage[key] = { utilization: window.utilization, resets_at: window.resets_at ?? null };
        }
        if (!Object.keys(usage).length) throw new Error('Claude usage service returned no limits.');
        const limits = { usage, plan, updatedAt: Date.now() };
        const temporary = `${file}.${process.pid}.tmp`;
        fs.writeFileSync(temporary, JSON.stringify(limits), { mode: 0o600 });
        fs.renameSync(temporary, file);
        return { limits, error: null };
    } catch (error) {
        let limits = null;
        try { limits = JSON.parse(fs.readFileSync(file, 'utf8')); } catch {}
        return { limits, error: error.name === 'TimeoutError' ? 'Claude usage request timed out.' : error.message };
    }
}
