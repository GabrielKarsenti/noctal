import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { DatabaseSync } from 'node:sqlite';
import { createZstdDecompress } from 'node:zlib';
import { pathToFileURL } from 'node:url';
import { readChatGPT } from './chatgpt.mjs';
import { readClaudeChats } from './claude.mjs';

// Search index for the Chats window. Unlike the usage collector, this keeps the
// words of each chat (yours and the agent's, never tool output), so it lives in
// its own private database on this Mac and nothing here goes to the iPhone feed.

const home = os.homedir();
const root = process.env.AI_USAGE_DATA_DIR ?? path.join(home, 'Library', 'Application Support', 'AI Usage');
const codexHome = process.env.CODEX_HOME ?? path.join(home, '.codex');
const claudeHome = process.env.CLAUDE_HOME ?? path.join(home, '.claude');
const version = 2;
const maxText = 20_000;
const maxLine = 24 * 1024 * 1024;

const secrets = [
    /\b(?:sk|pk|rk)-[A-Za-z0-9_-]{16,}/g, /\bgh[pousr]_[A-Za-z0-9]{20,}/g, /\bgithub_pat_[A-Za-z0-9_]{20,}/g,
    /\bxox[abprs]-[A-Za-z0-9-]{10,}/g, /\bAKIA[A-Z0-9]{16}\b/g, /\bBearer\s+[A-Za-z0-9._~+/-]{16,}=*/g,
    /\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,}/g,
    /-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)/g,
];
export function redact(text) {
    return secrets.reduce((value, pattern) => value.replace(pattern, '[redacted key]'), text);
}

// Drops what the apps add around a prompt and keeps what the person wrote.
export function cleanPrompt(raw) {
    let text = String(raw ?? '')
        .replace(/<system-reminder\b[^>]*>[\s\S]*?<\/system-reminder(?:\s[^>]*)?>/g, '')
        .replace(/<\/?pasted_content\b[^>]*>/g, '');
    // Codex puts app context first and the request under a fixed heading.
    const request = text.lastIndexOf('## My request for Codex:');
    if (request >= 0) text = text.slice(request + '## My request for Codex:'.length);
    text = text.trim();
    if (/^<(?:command-|local-command|task-notification|bash-|user-prompt|environment_context|user_instructions|side-sessions-event|ci-monitor-event|turn_aborted|subagent)/.test(text)) return '';
    if (/^(?:# AGENTS\.md instructions|\[SYSTEM NOTIFICATION|\[Request interrupted)/.test(text)) return '';
    return redact(text).slice(0, maxText);
}

function titleFrom(text) {
    const line = redact(String(text ?? '')).split('\n').map(part => part.trim()).find(Boolean) ?? '';
    return /^[[{]/.test(line) ? '' : line.slice(0, 140);
}

function emptyState() {
    return { offset: 0, head: '', seq: 0, title: '', named: false, cwd: '', firstCwd: '', actions: [], files: [], items: false, last: '', turn: '', script: false, prompts: 0 };
}
function act(state, text) {
    const line = redact(String(text)).replace(/\s+/g, ' ').trim().slice(0, 140);
    if (line && state.actions.at(-1) !== line) state.actions = [...state.actions, line].slice(-30);
}
function touch(state, file) {
    if (!file) return;
    state.files = [...state.files.filter(name => name !== file), file].slice(-20);
    act(state, `Edited ${path.basename(file)}`);
}

// Each reader takes one record and returns the messages it holds.
export function readClaudeRecord(entry, state) {
    if (entry.cwd) { state.cwd = entry.cwd; state.firstCwd ||= entry.cwd; }
    // Set by `claude -p` and other programs that run Claude for one answer.
    if (entry.entrypoint) state.script = String(entry.entrypoint).startsWith('sdk');
    if (entry.type === 'custom-title' && entry.customTitle) { state.title = titleFrom(entry.customTitle); state.named = true; }
    if (entry.type === 'ai-title' && entry.aiTitle && !state.named) state.title = titleFrom(entry.aiTitle);
    if (entry.isSidechain) return [];
    const at = Date.parse(entry.timestamp) || null;
    if (entry.type === 'assistant') {
        if (entry.message?.model === '<synthetic>') return [];
        const out = [];
        for (const block of entry.message?.content ?? []) {
            if (block?.type === 'text' && block.text?.trim()) out.push({ role: 'assistant', at, text: redact(block.text.trim()).slice(0, maxText) });
            if (block?.type !== 'tool_use') continue;
            const input = block.input ?? {};
            if (['Edit', 'Write', 'NotebookEdit'].includes(block.name)) touch(state, input.file_path ?? input.notebook_path);
            else if (block.name === 'Bash') act(state, input.description ?? 'Ran a command');
            else if (['Agent', 'Task'].includes(block.name)) act(state, `Started a helper: ${input.description ?? 'task'}`);
        }
        return out;
    }
    let content = null;
    if (entry.type === 'user' && !entry.isMeta && !entry.isCompactSummary) content = entry.message?.content;
    if (entry.type === 'attachment' && entry.attachment?.type === 'queued_command' && entry.attachment.commandMode === 'prompt') content = entry.attachment.prompt;
    const origin = (entry.origin ?? entry.attachment?.origin)?.kind;
    if (content == null || (origin && !['human', 'voice-call'].includes(origin))) return [];
    if (Array.isArray(content)) {
        if (content.some(block => block?.type === 'tool_result')) return [];
        content = content.filter(block => block?.type === 'text').map(block => cleanPrompt(block.text)).filter(Boolean).join('\n');
    }
    const text = cleanPrompt(content);
    if (!text) return [];
    if (!state.title) state.title = titleFrom(text);
    return [{ role: 'user', at, text }];
}

function codexText(content) {
    if (typeof content === 'string') return content;
    return (content ?? []).map(part => part?.text ?? '').filter(Boolean).join('\n');
}
export function readCodexRecord(entry, state, startedAt = 0) {
    const payload = entry.payload ?? {}, at = Date.parse(entry.timestamp) || null;
    if (entry.type === 'turn_context' && payload.cwd) state.cwd = payload.cwd;
    // A forked chat repeats its parent's records with their original dates.
    if (entry.type !== 'event_msg' || (at && at < startedAt - 1000)) return [];
    if (payload.type === 'task_started' || payload.type === 'turn_started') state.turn = 'working';
    if (/^(?:task|turn)_complete/.test(payload.type)) state.turn = 'finished';
    if (/^(?:task|turn)_aborted$/.test(payload.type)) state.turn = 'interrupted';
    let role = null, text = '';
    if (payload.type === 'item_completed' && payload.item) {
        const item = payload.item, kind = String(item.type).toLowerCase();
        if (kind === 'usermessage') { state.items = true; role = 'user'; text = codexText(item.content); }
        if (kind === 'agentmessage') { state.items = true; role = 'assistant'; text = codexText(item.content); }
        if (kind === 'filechange') for (const file of Object.keys(item.changes ?? {})) touch(state, file);
        if (kind === 'commandexecution') {
            const script = Array.isArray(item.command) ? item.command.at(-1) : item.command;
            act(state, `Ran ${String(script ?? 'a command').split('\n')[0].slice(0, 100)}`);
        }
    } else if (!state.items && payload.type === 'user_message') { role = 'user'; text = payload.message; }
    else if (!state.items && payload.type === 'agent_message') { role = 'assistant'; text = payload.message; }
    if (!role) return [];
    text = role === 'user' ? cleanPrompt(text) : redact(String(text ?? '').trim()).slice(0, maxText);
    if (!text) return [];
    if (role === 'user' && !state.title) state.title = titleFrom(text);
    return [{ role, at, text }];
}

// Transcripts hold screenshots and command output on very long lines. Look for
// the few record types that matter before paying to decode one.
const wanted = {
    claude: ['"type":"assistant"', '"type":"user"', '"type":"custom-title"', '"type":"ai-title"', '"type":"queued_command"'].map(text => Buffer.from(text)),
    codex: ['"type":"event_msg"', '"type":"turn_context"'].map(text => Buffer.from(text)),
};
const toolResult = Buffer.from('"type":"tool_result"');
function decode(line, agent) {
    if (line.length > maxLine) return null;
    const head = agent === 'codex' ? line.subarray(0, 300) : line;
    if (!wanted[agent].some(marker => head.includes(marker))) return null;
    if (agent === 'claude' && line.subarray(0, 4000).includes(toolResult)) return null;
    try { return JSON.parse(line.toString('utf8')); } catch { return null; }
}

async function* chunks(file, offset) {
    const source = fs.createReadStream(file, { start: offset, highWaterMark: 4 * 1024 * 1024 });
    yield* file.endsWith('.zst') ? source.pipe(createZstdDecompress()) : source;
}

export function openIndex(folder = root) {
    fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
    const file = path.join(folder, 'chats.sqlite');
    if (!fs.existsSync(file)) fs.closeSync(fs.openSync(file, 'a', 0o600));
    const db = new DatabaseSync(file);
    db.exec(`PRAGMA busy_timeout=8000; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS chats(id TEXT PRIMARY KEY, agent TEXT, title TEXT, size INTEGER, mtime REAL, version INTEGER, state TEXT);
        CREATE TABLE IF NOT EXISTS messages(n INTEGER PRIMARY KEY, chat TEXT NOT NULL, seq INTEGER, role TEXT, at REAL, text TEXT);
        CREATE INDEX IF NOT EXISTS messages_chat ON messages(chat, seq);
        CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(text, content='messages', content_rowid='n', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
        CREATE TRIGGER IF NOT EXISTS words_in AFTER INSERT ON messages BEGIN INSERT INTO words(rowid, text) VALUES (new.n, new.text); END;
        CREATE TRIGGER IF NOT EXISTS words_out AFTER DELETE ON messages BEGIN INSERT INTO words(words, rowid, text) VALUES ('delete', old.n, old.text); END;`);
    return db;
}

function codexSources() {
    let names;
    try { names = fs.readdirSync(codexHome).filter(name => /^state_\d+\.sqlite$/.test(name)); } catch { return []; }
    names.sort((a, b) => parseInt(b.slice(6)) - parseInt(a.slice(6)));
    if (!names.length) return [];
    const db = new DatabaseSync(path.join(codexHome, names[0]), { readOnly: true });
    let rows;
    try {
        db.exec('PRAGMA busy_timeout=3000');
        rows = db.prepare(`SELECT id, rollout_path AS file, created_at AS created, updated_at AS updated, archived, cwd,
            COALESCE(NULLIF(name,''), NULLIF(title,''), '') AS title FROM threads
            WHERE source NOT LIKE '{"subagent"%'`).all();
    } finally { db.close(); }
    return rows.flatMap(row => {
        const file = [row.file, `${row.file}.zst`].find(name => fs.existsSync(name));
        return file ? [{ id: row.id, agent: 'codex', file, title: titleFrom(cleanPrompt(row.title)), cwd: row.cwd, updated: row.updated * 1000, started: row.created * 1000, archived: Boolean(row.archived) }] : [];
    });
}
function claudeSources() {
    const projects = path.join(claudeHome, 'projects'), found = new Map();
    let folders;
    try { folders = fs.readdirSync(projects); } catch { return []; }
    for (const folder of folders) {
        let names;
        try { names = fs.readdirSync(path.join(projects, folder)); } catch { continue; }
        for (const name of names) {
            if (!/^[0-9a-f-]{36}\.jsonl$/i.test(name)) continue;
            const file = path.join(projects, folder, name), updated = fs.statSync(file).mtimeMs, id = name.slice(0, -6).toLowerCase();
            if ((found.get(id)?.updated ?? 0) < updated) found.set(id, { id, agent: 'claude', file, title: '', cwd: '', updated, started: 0, archived: false });
        }
    }
    return [...found.values()];
}
export function sources() {
    return [...codexSources(), ...claudeSources()].sort((a, b) => b.updated - a.updated);
}

// Reads only what was added since last time. A file that shrank or changed at
// the front is read again from the start.
export async function indexChat(db, source) {
    const stat = fs.statSync(source.file), packed = source.file.endsWith('.zst');
    const old = db.prepare('SELECT * FROM chats WHERE id=?').get(source.id);
    if (old && old.version === version && old.size === stat.size && old.mtime === stat.mtimeMs) return false;
    let state = old?.version === version ? JSON.parse(old.state) : emptyState();
    const probe = Buffer.alloc(200), handle = fs.openSync(source.file, 'r');
    const read = fs.readSync(handle, probe, 0, 200, 0);
    fs.closeSync(handle);
    const head = probe.subarray(0, read).toString('base64');
    const append = Boolean(old) && !packed && state.offset > 0 && state.offset <= stat.size && state.head === head;
    if (!append) state = emptyState();
    state.head = head;
    const found = [];
    const take = line => {
        const entry = line.length ? decode(line, source.agent) : null;
        if (!entry) return;
        const messages = source.agent === 'codex' ? readCodexRecord(entry, state, source.started) : readClaudeRecord(entry, state);
        for (const message of messages) {
            const key = `${message.role}:${message.text}`;
            if (key === state.last) continue;
            state.last = key.slice(0, 400);
            if (key.length > 400) state.last = key;
            if (message.role === 'user') state.prompts++;
            found.push({ ...message, seq: ++state.seq });
        }
    };
    let rest = [];
    for await (const chunk of chunks(source.file, append ? state.offset : 0)) {
        let start = 0;
        for (let end = chunk.indexOf(10); end >= 0; end = chunk.indexOf(10, start)) {
            const piece = chunk.subarray(start, end);
            const line = rest.length ? Buffer.concat([...rest, piece]) : piece;
            rest = [];
            take(line);
            state.offset += line.length + 1;
            start = end + 1;
        }
        if (start < chunk.length) rest.push(Buffer.from(chunk.subarray(start)));
    }
    if (packed && rest.length) take(Buffer.concat(rest));
    db.exec('BEGIN IMMEDIATE');
    try {
        if (!append) db.prepare('DELETE FROM messages WHERE chat=?').run(source.id);
        const add = db.prepare('INSERT INTO messages(chat, seq, role, at, text) VALUES(?,?,?,?,?)');
        for (const message of found) add.run(source.id, message.seq, message.role, message.at, message.text);
        db.prepare('INSERT OR REPLACE INTO chats VALUES(?,?,?,?,?,?,?)').run(source.id, source.agent, state.title, stat.size, stat.mtimeMs, version, JSON.stringify(state));
        db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
    return true;
}

export async function indexAll(db, progress = () => {}) {
    const all = sources(), known = new Map(db.prepare('SELECT id, size, mtime, version FROM chats').all().map(row => [row.id, row]));
    const stale = all.filter(source => {
        const row = known.get(source.id);
        try { const stat = fs.statSync(source.file); return !row || row.version !== version || row.size !== stat.size || row.mtime !== stat.mtimeMs; } catch { return false; }
    });
    let done = 0, failed = 0;
    for (const source of stale) {
        try { await indexChat(db, source); } catch { failed++; }
        progress({ done: ++done, total: stale.length });
    }
    // Forget the words of chats that were deleted from the Mac.
    const ids = new Set(all.map(source => source.id));
    if (all.length) for (const id of known.keys()) if (!ids.has(id)) {
        db.prepare('DELETE FROM messages WHERE chat=?').run(id);
        db.prepare('DELETE FROM chats WHERE id=?').run(id);
    }
    return { finished: true, total: stale.length, failed };
}

function present(source, row) {
    const state = row ? JSON.parse(row.state) : null;
    // `claude --resume` files a chat under the folder it began in.
    const cwd = source.agent === 'claude' ? state?.firstCwd || state?.cwd || '' : source.cwd || state?.cwd || '';
    return {
        id: source.id, agent: source.agent, title: source.title || state?.title || 'Untitled chat', cwd,
        project: cwd ? (cwd === home ? 'Home' : path.basename(cwd)) : '', updated: source.updated, archived: source.archived,
        indexed: Boolean(row), messages: state?.seq ?? 0, turn: state?.turn ?? '',
        oneOff: Boolean(state?.script && state.prompts < 2),
    };
}
// Web chats are known by title only, from the exports the person imported.
function webChats() {
    const pick = (read, agent) => {
        try { return read(root).chats.map(chat => ({ id: chat.id, agent, title: titleFrom(chat.title) || 'Untitled chat', cwd: '', project: '', updated: chat.updatedAt ?? 0, archived: Boolean(chat.archived), indexed: true, messages: 0, turn: '', oneOff: false })); } catch { return []; }
    };
    return [...pick(readChatGPT, 'chatgpt'), ...pick(readClaudeChats, 'claudeWeb')];
}
export function listChats(db) {
    const rows = new Map(db.prepare('SELECT id, state FROM chats').all().map(row => [row.id, row]));
    const local = sources().map(source => present(source, rows.get(source.id))).filter(chat => chat.indexed ? chat.messages > 0 : chat.title !== 'Untitled chat');
    const ids = new Set(local.map(chat => chat.id));
    return [...local, ...webChats().filter(chat => !ids.has(chat.id))].sort((a, b) => b.updated - a.updated);
}

export function searchQuery(text) {
    const terms = String(text ?? '').normalize('NFKC').match(/[\p{L}\p{N}]+/gu) ?? [];
    return terms.slice(0, 12).map(term => `"${term}"*`).join(' AND ');
}
// A preview is cut from the middle of a message, so links can be cut too.
export const plainPreview = text => text.replace(/\s+/g, ' ')
    .replace(/!?\[([^\]]*)\]\([^)]*(?:\)|$)/g, '$1').replace(/\]\([^)]*(?:\)|$)/g, '')
    .replace(/\*\*|`+|(?<=^|\s)#{1,6}\s/g, '').trim();

export function searchChats(db, text) {
    const query = searchQuery(text);
    if (!query) return [];
    const terms = String(text).toLowerCase().split(/\s+/).filter(Boolean), hits = new Map();
    for (const chat of listChats(db)) {
        const name = `${chat.title} ${chat.project}`.toLowerCase();
        if (terms.every(term => name.includes(term))) hits.set(chat.id, { id: chat.id, inTitle: true, count: 0, role: '', snippet: '' });
    }
    const rows = db.prepare(`SELECT m.chat AS id, m.role AS role, snippet(words, 0, '', '', '…', 18) AS snippet
        FROM words JOIN messages m ON m.n = words.rowid WHERE words MATCH ? ORDER BY words.rank LIMIT 600`).all(query);
    for (const row of rows) {
        const hit = hits.get(row.id) ?? { id: row.id, inTitle: false, count: 0, role: '', snippet: '' };
        if (!hit.snippet) { hit.snippet = plainPreview(row.snippet); hit.role = row.role; }
        hit.count++;
        hits.set(row.id, hit);
    }
    return [...hits.values()];
}

// Codex can keep the log of a chat that its own list leaves out. The iPhone
// shows such a chat while it's recent, so it can still be read by itself.
function unlistedCodex(id) {
    const folder = path.join(codexHome, 'sessions');
    let name;
    try { name = fs.readdirSync(folder, { recursive: true }).find(file => path.basename(file).startsWith('rollout-') && file.endsWith(`${id}.jsonl`)); } catch { return undefined; }
    if (!name) return undefined;
    const file = path.join(folder, name), start = Buffer.alloc(1 << 20), handle = fs.openSync(file, 'r');
    const read = fs.readSync(handle, start, 0, start.length, 0);
    fs.closeSync(handle);
    let meta = {};
    try { meta = JSON.parse(start.subarray(0, read).toString('utf8').split('\n', 1)[0]).payload ?? {}; } catch { /* The words are still readable without it. */ }
    return { id, agent: 'codex', file, title: '', cwd: meta.cwd ?? '', updated: fs.statSync(file).mtimeMs, started: Date.parse(meta.timestamp) || 0, archived: false };
}
export async function readChat(db, id) {
    const source = sources().find(item => item.id === id) ?? unlistedCodex(id);
    if (!source) return { error: 'This chat is no longer on this Mac.' };
    await indexChat(db, source);
    const row = db.prepare('SELECT id, state FROM chats WHERE id=?').get(id), state = JSON.parse(row.state);
    const recent = db.prepare('SELECT seq, role, at, text FROM messages WHERE chat=? ORDER BY seq DESC LIMIT 60').all(id).reverse();
    const first = db.prepare("SELECT text FROM messages WHERE chat=? AND role='user' ORDER BY seq LIMIT 1").get(id);
    return { chat: present(source, row), first: first?.text ?? '', messages: recent, actions: state.actions, files: state.files.map(file => path.basename(file)) };
}

async function main([command, argument]) {
    const db = openIndex(), print = value => process.stdout.write(JSON.stringify(value) + '\n');
    try {
        if (command === 'list') print({ chats: listChats(db) });
        else if (command === 'index') print(await indexAll(db, print));
        else if (command === 'search') print({ hits: searchChats(db, argument) });
        else if (command === 'chat') {
            if (!/^[a-f0-9-]{20,50}$/i.test(argument ?? '')) throw new Error('Invalid chat identifier.');
            print(await readChat(db, argument.toLowerCase()));
        } else throw new Error('Unknown command.');
    } catch (error) { print({ error: error.message }); process.exitCode = 1; } finally { db.close(); }
}
if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) await main(process.argv.slice(2));
