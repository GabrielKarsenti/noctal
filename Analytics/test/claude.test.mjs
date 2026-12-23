import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseClaudeLines } from '../claude.mjs';

test('merges streamed duplicates, counts cache as input, and pairs tool results', () => {
    const usage = { input_tokens: 2, cache_read_input_tokens: 100, cache_creation_input_tokens: 10, output_tokens: 5 };
    const lines = [
        { type: 'user', sessionId: 's1', cwd: '/x/proj', timestamp: '2026-11-15T10:00:00Z', promptId: 'p1', message: { role: 'user', content: 'Fix the build\nmore' } },
        { type: 'assistant', timestamp: '2026-11-15T10:00:01Z', message: { id: 'm1', model: 'claude-opus-5-5', usage, content: [{ type: 'thinking' }] } },
        { type: 'assistant', timestamp: '2026-11-15T10:00:02Z', message: { id: 'm1', model: 'claude-opus-5-5', usage, content: [{ type: 'tool_use', id: 't1', name: 'Bash' }] } },
        { type: 'user', timestamp: '2026-11-15T10:00:05Z', message: { content: [{ type: 'tool_result', tool_use_id: 't1', is_error: true }] } },
        { type: 'assistant', timestamp: '2026-11-15T10:00:06Z', message: { id: 'm2', model: '<synthetic>', usage, content: [] } },
        'not json',
    ].map(x => typeof x === 'string' ? x : JSON.stringify(x));
    const r = parseClaudeLines(lines, 'fallback');
    assert.equal(r.sessionId, 's1');
    assert.equal(r.title, 'Fix the build');
    assert.equal(r.events.length, 1);
    assert.equal(r.events[0].input, 112);
    assert.equal(r.events[0].cached, 100);
    assert.equal(r.events[0].total, 117);
    assert.equal(r.tools[0].status, 'failed');
    assert.equal(r.tools[0].durationMs, 3000);
    assert.equal(r.turns.length, 1);
    assert.equal(r.parseErrors, 1);
});

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { summarizeClaudeExportChat, importClaude, readClaudeChats } from '../claude.mjs';

const exportChat = {
    uuid: '11111111-2222-3333-4444-555555555555', name: 'Trip ideas', created_at: '2026-11-10T15:00:00Z', updated_at: '2026-11-11T15:00:00Z',
    chat_messages: [
        { uuid: 'a', sender: 'human', text: 'Plan a trip', content: [{ type: 'text', text: 'Plan a trip' }], created_at: '2026-11-10T15:00:00Z' },
        { uuid: 'b', sender: 'assistant', text: '', content: [{ type: 'text', text: 'Here is a plan for you' }, { type: 'tool_use', name: 'x' }], created_at: '2026-11-11T03:00:00Z' },
        { uuid: 'b', sender: 'assistant', content: [{ type: 'text', text: 'duplicate' }], created_at: '2026-11-11T03:00:00Z' },
    ],
};

test('summarizes a claude.ai export conversation by Eastern day', () => {
    const chat = summarizeClaudeExportChat(exportChat);
    assert.equal(chat.title, 'Trip ideas');
    assert.equal(chat.complete, true);
    assert.deepEqual(chat.days.map(d => [d.date, d.prompts, d.replies]), [['2026-11-10', 1, 1]]);
    assert.equal(chat.days[0].replyWords, 6);
    assert.equal(summarizeClaudeExportChat({ uuid: 'bad' }), null);
});

test('imports a claude.ai export ZIP and merges by conversation ID', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'claude-import-'));
    fs.writeFileSync(path.join(dir, 'conversations.json'), JSON.stringify([exportChat]));
    execFileSync('/usr/bin/zip', ['-q', '-j', path.join(dir, 'data.zip'), path.join(dir, 'conversations.json')]);
    assert.equal(importClaude(dir, [path.join(dir, 'data.zip')]).count, 1);
    assert.equal(importClaude(dir, [path.join(dir, 'conversations.json')]).count, 1);
    assert.equal(readClaudeChats(dir).chats.length, 1);
    fs.rmSync(dir, { recursive: true });
});

import { readClaudeLimits } from '../claude.mjs';
import fsLimits from 'node:fs';
import osLimits from 'node:os';
import pathLimits from 'node:path';

test('fetches Claude limits, caches only percentages, and falls back to the cache', async () => {
    const root = fsLimits.mkdtempSync(pathLimits.join(osLimits.tmpdir(), 'aiu-'));
    const body = { five_hour: { utilization: 42, resets_at: '2026-11-16T03:00:00Z' }, seven_day: { utilization: 12, resets_at: null }, seven_day_opus: null };
    let sentAuth;
    const ok = await readClaudeLimits(root, { signIn: () => ({ token: 'secret-token', plan: 'max' }),
        fetchImpl: async (_url, init) => { sentAuth = init.headers.Authorization; return { ok: true, json: async () => body }; } });
    assert.equal(ok.error, null);
    assert.equal(sentAuth, 'Bearer secret-token');
    assert.deepEqual(Object.keys(ok.limits.usage), ['five_hour', 'seven_day']);
    assert.ok(!fsLimits.readFileSync(pathLimits.join(root, 'claude-limits.json'), 'utf8').includes('secret-token'));
    const offline = await readClaudeLimits(root, { signIn: () => { throw new Error('denied'); } });
    assert.equal(offline.error, 'denied');
    assert.equal(offline.limits.usage.five_hour.utilization, 42);
});
