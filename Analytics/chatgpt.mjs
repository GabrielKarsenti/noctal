import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

const conversationFile = /^conversations(?:[-_]\d+)?\.json$/i;
const dateFormatter = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/New_York' });
const maxFileBytes = 256 * 1024 * 1024;
const fields = ['prompts', 'replies', 'promptWords', 'replyWords', 'promptTokens', 'replyTokens'];

function* readExportFiles(file) {
    if (path.extname(file).toLowerCase() === '.json') {
        if (fs.statSync(file).size > maxFileBytes) throw new Error('Select smaller, numbered conversation JSON files.');
        yield fs.readFileSync(file, 'utf8');
        return;
    }
    if (path.extname(file).toLowerCase() !== '.zip') throw new Error('Choose a ChatGPT export ZIP or conversation JSON file.');
    const archive = path.resolve(file);
    const list = execFileSync('/usr/bin/unzip', ['-Z1', archive], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
    const members = list.split(/\r?\n/).filter(name => conversationFile.test(path.basename(name)) && /^[\w./ -]+$/.test(name));
    if (!members.length) throw new Error('This ZIP has no ChatGPT conversation JSON. Older HTML-only exports need a fresh export.');
    for (const member of members) yield execFileSync('/usr/bin/unzip', ['-p', archive, member], { encoding: 'utf8', maxBuffer: maxFileBytes });
}

function conversationMessages(chat) {
    const mapping = chat.mapping;
    const messages = [];
    const seen = new Set();
    for (let id = chat.current_node; id && Object.hasOwn(mapping, id) && !seen.has(id); id = mapping[id].parent) {
        seen.add(id);
        const message = mapping[id].message;
        if (message) messages.push(message);
    }
    if (seen.size) return { messages: messages.reverse(), complete: true };
    return { messages: Object.values(mapping).map(node => node?.message).filter(Boolean).sort((a, b) => (a.create_time ?? 0) - (b.create_time ?? 0)), complete: false };
}

function seconds(value) {
    return typeof value === 'number' && Number.isFinite(value) && value > 0 && value < 253402300799 ? value : null;
}

export function summarizeExportChat(chat) {
    const id = chat.conversation_id ?? chat.id;
    if (typeof id !== 'string' || !/^[a-f0-9-]{20,50}$/i.test(id) || !chat.mapping || typeof chat.mapping !== 'object') return null;
    const days = new Map();
    const seen = new Set();
    const undated = Object.fromEntries(fields.map(field => [field, 0]));
    let model = null;
    const history = conversationMessages(chat);
    for (const message of history.messages) {
        if (message.id && seen.has(message.id)) continue;
        if (message.id) seen.add(message.id);
        const role = message.author?.role;
        if (!['user', 'assistant'].includes(role) || message.metadata?.is_visually_hidden_from_conversation) continue;
        if (message.recipient && message.recipient !== 'all') continue;
        const content = message.content;
        if (!content || !['text', 'multimodal_text', 'code', 'audio'].includes(content.content_type)) continue;
        const body = Array.isArray(content.parts)
            ? content.parts.filter(part => typeof part === 'string').join('\n')
            : typeof content.text === 'string' ? content.text : '';
        const timestamp = seconds(message.create_time);
        const date = timestamp ? dateFormatter.format(timestamp * 1000) : null;
        const counts = date ? days.get(date) ?? Object.fromEntries(fields.map(field => [field, 0])) : undated;
        const prompt = role === 'user';
        counts[prompt ? 'prompts' : 'replies']++;
        counts[prompt ? 'promptWords' : 'replyWords'] += body.trim() ? body.trim().split(/\s+/u).length : 0;
        counts[prompt ? 'promptTokens' : 'replyTokens'] += Math.ceil(body.length / 4);
        if (date) days.set(date, counts);
        if (!prompt && typeof message.metadata?.model_slug === 'string') model = message.metadata.model_slug.slice(0, 80);
    }
    return {
        id, title: safeTitle(chat.title), model, source: 'export', archived: Boolean(chat.is_archived),
        updatedAt: seconds(chat.update_time) ?? seconds(chat.create_time),
        days: [...days].map(([date, counts]) => ({ date, ...counts })), undated, complete: history.complete,
    };
}

export function safeTitle(title) {
    return (typeof title === 'string' ? title.replace(/sk-[A-Za-z0-9_-]{16,}/g, '[redacted key]').trim().split('\n')[0].slice(0, 180) : '') || 'Untitled chat';
}

export function readSnapshot(file) {
    try {
        const data = JSON.parse(fs.readFileSync(file, 'utf8'));
        if (Array.isArray(data.chats)) return data;
    } catch (error) {
        if (error.code !== 'ENOENT') throw error;
    }
    return { chats: [], updatedAt: null };
}

export function mergeChats(...groups) {
    const chats = new Map();
    for (const chat of groups.flat()) {
        const previous = chats.get(chat.id);
        if (previous?.complete && !chat.complete) {
            if ((chat.updatedAt ?? 0) > (previous.updatedAt ?? 0)) chats.set(chat.id, { ...previous, newerHistoryAvailable: true });
            continue;
        }
        if (!previous || (!previous.complete && chat.complete) || (chat.updatedAt ?? 0) >= (previous.updatedAt ?? 0)) chats.set(chat.id, chat);
    }
    return [...chats.values()];
}

export function readChatGPT(root) {
    const history = readSnapshot(path.join(root, 'chatgpt-history.json'));
    const imported = readSnapshot(path.join(root, 'chatgpt-imports.json'));
    return { chats: mergeChats(history.chats, imported.chats), snapshotAt: history.updatedAt, importedAt: imported.updatedAt };
}

export function importChatGPT(root, files) {
    const chats = [];
    for (const file of files) {
        for (const json of readExportFiles(file)) {
            let data;
            try { data = JSON.parse(json); }
            catch { throw new Error('A selected conversation file contains invalid JSON.'); }
            const conversations = Array.isArray(data) ? data : data.conversations;
            if (!Array.isArray(conversations)) throw new Error('The selected file is missing a ChatGPT conversation list.');
            for (const conversation of conversations) {
                const chat = summarizeExportChat(conversation);
                if (chat) chats.push(chat);
            }
        }
    }
    if (!chats.length) throw new Error('No ChatGPT conversations were found in the selected files.');
    const file = path.join(root, 'chatgpt-imports.json');
    const updatedAt = Date.now();
    const merged = mergeChats(readSnapshot(file).chats, chats);
    const temporary = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, JSON.stringify({ updatedAt, chats: merged }), { mode: 0o600 });
    fs.renameSync(temporary, file);
    return { count: new Set(chats.map(chat => chat.id)).size };
}
