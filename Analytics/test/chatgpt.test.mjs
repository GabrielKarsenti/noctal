import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { importChatGPT, readChatGPT, summarizeExportChat } from '../chatgpt.mjs';

const id = '12345678-1234-1234-1234-123456789abc';
const timestamp = Date.parse('2026-11-10T23:00:00Z') / 1000;
const message = (id, role, text, properties = {}) => ({
    id, author: { role }, create_time: timestamp, recipient: 'all',
    content: { content_type: 'text', parts: [text] }, ...properties,
});
const conversation = {
    id, title: 'Import test', update_time: timestamp, current_node: 'reply',
    mapping: {
        prompt: { parent: null, message: message('prompt', 'user', 'test question') },
        tool: { parent: 'prompt', message: message('tool', 'assistant', 'private tool payload', { recipient: 'python' }) },
        reply: { parent: 'tool', message: message('reply', 'assistant', 'test reply', { metadata: { model_slug: 'gpt-test' } }) },
        other: { parent: 'prompt', message: message('other', 'assistant', 'regenerated reply') },
    },
};

test('uses the saved chat branch and counts visible text without storing messages', () => {
    const chat = summarizeExportChat(conversation);
    assert.equal(chat.complete, true);
    assert.equal(chat.model, 'gpt-test');
    assert.deepEqual(chat.days, [{ date: '2026-11-10', prompts: 1, replies: 1, promptWords: 2, replyWords: 2, promptTokens: 4, replyTokens: 3 }]);
    assert.doesNotMatch(JSON.stringify(chat), /test question|private tool payload|regenerated reply/);
});

test('imports numbered JSON from ZIP and merges repeated imports by ID', t => {
    const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'ai-usage-import-'));
    t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
    const file = path.join(directory, 'conversations-000.json');
    const archive = path.join(directory, 'export.zip');
    fs.writeFileSync(file, JSON.stringify([conversation]));
    execFileSync('/usr/bin/zip', ['-q', archive, path.basename(file)], { cwd: directory });
    assert.equal(importChatGPT(directory, [archive]).count, 1);
    fs.writeFileSync(file, JSON.stringify([{ ...conversation, title: 'Updated title', update_time: timestamp + 60 }]));
    importChatGPT(directory, [file]);
    const result = readChatGPT(directory).chats;
    assert.equal(result.length, 1);
    assert.equal(result[0].title, 'Updated title');
    fs.writeFileSync(file, '{broken');
    assert.throws(() => importChatGPT(directory, [file]), /invalid JSON/);
    assert.equal(readChatGPT(directory).chats[0].title, 'Updated title');
});
