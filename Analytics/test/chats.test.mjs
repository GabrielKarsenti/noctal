import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { zstdCompressSync } from 'node:zlib';
import { DatabaseSync } from 'node:sqlite';

const base = fs.mkdtempSync(path.join(os.tmpdir(), 'noctal-chats-'));
process.env.AI_USAGE_DATA_DIR = path.join(base, 'usage');
process.env.CLAUDE_HOME = path.join(base, 'claude');
process.env.CODEX_HOME = path.join(base, 'codex');
const { cleanPrompt, indexAll, listChats, openIndex, plainPreview, readChat, redact, searchChats, searchQuery } = await import('../chats.mjs');
test.after(() => fs.rmSync(base, { recursive: true, force: true }));

const claudeId = '11111111-2222-4333-8444-555555555555', codexId = '01a27cca-1de2-7381-9be1-fb47caba2be9', packedId = '01a27cca-1de2-7381-9be1-fb47caba2bff';
const lines = entries => entries.map(entry => JSON.stringify(entry)).join('\n') + '\n';
const claudeFile = path.join(base, 'claude/projects/-x-proj', `${claudeId}.jsonl`);
const user = (text, extra = {}) => ({ type: 'user', cwd: '/x/proj', timestamp: '2026-12-01T10:00:00Z', message: { role: 'user', content: text }, ...extra });
const reply = (...content) => ({ message: { id: 'm', model: 'claude-opus-5-6', content }, type: 'assistant', cwd: '/x/proj/deeper', timestamp: '2026-12-01T10:01:00Z' });
const item = (value, at = '2026-12-02T10:00:00Z') => ({ timestamp: at, type: 'event_msg', payload: { type: 'item_completed', item: value } });

function build() {
    fs.mkdirSync(path.dirname(claudeFile), { recursive: true });
    fs.writeFileSync(claudeFile, lines([
        user('Fix the zebra crossing'), user('hidden meta', { isMeta: true }), user('peer words', { origin: { kind: 'peer' } }), user('side words', { isSidechain: true }),
        reply({ type: 'text', text: 'Painted the stripes' }, { type: 'tool_use', name: 'Edit', input: { file_path: '/x/proj/Road.swift' } }),
        { type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: 't', content: 'toolonlyword' }] } },
        { type: 'custom-title', customTitle: 'Road work' },
    ]));
    const sessions = path.join(base, 'codex/sessions');
    fs.mkdirSync(sessions, { recursive: true });
    const plain = path.join(sessions, `rollout-${codexId}.jsonl`), packed = path.join(sessions, `rollout-${packedId}.jsonl`);
    fs.writeFileSync(plain, lines([
        item({ type: 'UserMessage', content: [{ type: 'text', text: 'Inherited walrus' }] }, '2026-11-01T10:00:00Z'),
        { timestamp: '2026-12-02T10:00:00Z', type: 'event_msg', payload: { type: 'task_started' } },
        item({ type: 'UserMessage', content: [{ type: 'text', text: 'Tune the giraffe' }] }),
        item({ type: 'AgentMessage', content: [{ type: 'Text', text: 'Giraffe tuned' }] }),
        item({ type: 'CommandExecution', command: ['zsh', '-lc', 'swift test'], aggregated_output: 'outputonlyword' }),
        { timestamp: '2026-12-02T10:05:00Z', type: 'event_msg', payload: { type: 'task_complete' } },
    ]));
    fs.writeFileSync(`${packed}.zst`, zstdCompressSync(Buffer.from(lines([{ timestamp: '2026-12-02T10:00:00Z', type: 'event_msg', payload: { type: 'user_message', message: 'Old penguin plan' } }]))));
    const state = new DatabaseSync(path.join(base, 'codex/state_5.sqlite'));
    state.exec('CREATE TABLE threads(id TEXT, rollout_path TEXT, created_at INTEGER, updated_at INTEGER, archived INTEGER, cwd TEXT, name TEXT, title TEXT, source TEXT)');
    const add = state.prepare('INSERT INTO threads VALUES(?,?,?,?,?,?,?,?,?)'), started = Date.parse('2026-12-02T09:59:59Z') / 1000;
    add.run(codexId, plain, started, started + 400, 0, '/x/zoo', 'Giraffe', '', 'vscode');
    add.run(packedId, packed, started, started + 10, 1, '/x/zoo', '', 'Penguins', 'cli');
    add.run('01a27cca-1de2-7381-9be1-000000000000', plain, started, started, 0, '/x/zoo', 'Helper', '', '{"subagent":{"other":"guardian"}}');
    state.close();
}

test('indexes both agents, searches their words and follows new messages', async () => {
    build();
    const db = openIndex(process.env.AI_USAGE_DATA_DIR);
    assert.equal((await indexAll(db)).total, 3);
    assert.equal(fs.statSync(path.join(process.env.AI_USAGE_DATA_DIR, 'chats.sqlite')).mode & 0o777, 0o600);
    const chats = Object.fromEntries(listChats(db).map(chat => [chat.id, chat]));
    assert.equal(Object.keys(chats).length, 3);
    assert.deepEqual([chats[claudeId].title, chats[claudeId].cwd, chats[claudeId].messages], ['Road work', '/x/proj', 2]);
    assert.deepEqual([chats[codexId].title, chats[codexId].turn, chats[codexId].messages], ['Giraffe', 'finished', 2]);
    assert.equal(chats[packedId].archived, true);
    assert.equal(chats[claudeId].oneOff, false);
    const ids = text => searchChats(db, text).map(hit => hit.id);
    assert.deepEqual(ids('zeb cross'), [claudeId]);
    assert.deepEqual(ids('penguin plan'), [packedId]);
    assert.deepEqual(ids('road'), [claudeId]);
    for (const absent of ['walrus', 'hidden', 'peer words', 'side words', 'toolonlyword', 'outputonlyword']) assert.deepEqual(ids(absent), [], absent);
    // A half-written last line waits for the rest of itself.
    const added = JSON.stringify(user('Now add an ostrich'));
    fs.appendFileSync(claudeFile, added.slice(0, 30));
    await indexAll(db);
    fs.appendFileSync(claudeFile, added.slice(30) + '\n');
    const chat = await readChat(db, claudeId);
    assert.deepEqual(chat.messages.map(message => message.text), ['Fix the zebra crossing', 'Painted the stripes', 'Now add an ostrich']);
    assert.deepEqual([chat.first, chat.files, chat.actions], ['Fix the zebra crossing', ['Road.swift'], ['Edited Road.swift']]);
    assert.equal((await indexAll(db)).total, 0);
    // A rewritten file replaces its old words, and a deleted one is forgotten.
    fs.writeFileSync(claudeFile, lines([user('Only a lizard remains', { entrypoint: 'sdk-cli' })]));
    await indexAll(db);
    assert.deepEqual([ids('zebra'), ids('lizard')], [[], [claudeId]]);
    assert.equal(listChats(db).find(item => item.id === claudeId).oneOff, true);
    fs.rmSync(claudeFile);
    await indexAll(db);
    assert.deepEqual(ids('lizard'), []);
    assert.match((await readChat(db, claudeId)).error, /no longer/);
    db.close();
});

test('reads a Codex chat that its own list leaves out', async () => {
    const id = '01a27cca-1de2-7381-9be1-aaaaaaaaaaaa', folder = path.join(base, 'codex/sessions/2026/12/02');
    fs.mkdirSync(folder, { recursive: true });
    fs.writeFileSync(path.join(folder, `rollout-2026-12-02T10-00-00-${id}.jsonl`), lines([
        { timestamp: '2026-12-02T10:00:00Z', type: 'session_meta', payload: { id, timestamp: '2026-12-02T10:00:00Z', cwd: '/x/zoo' } },
        item({ type: 'UserMessage', content: [{ type: 'text', text: 'Inherited walrus' }] }, '2026-11-01T10:00:00Z'),
        item({ type: 'UserMessage', content: [{ type: 'text', text: 'Feed the otter' }] }, '2026-12-02T10:00:01Z'),
        item({ type: 'AgentMessage', content: [{ type: 'Text', text: 'Otter fed' }] }, '2026-12-02T10:00:02Z'),
    ]));
    const db = openIndex(process.env.AI_USAGE_DATA_DIR);
    const { chat, messages } = await readChat(db, id);
    assert.deepEqual([chat.agent, chat.cwd, chat.messages], ['codex', '/x/zoo', 2]);
    assert.deepEqual(messages.map(message => message.text), ['Feed the otter', 'Otter fed']);
    assert.equal((await readChat(db, '01a27cca-1de2-7381-9be1-bbbbbbbbbbbb')).error, 'This chat is no longer on this Mac.');
    db.close();
});

test('keeps the words of a prompt and drops app text and keys', () => {
    assert.equal(cleanPrompt('<system-reminder>x</system-reminder>\nHello <pasted_content id="a">there</pasted_content id="a">'), 'Hello there');
    assert.equal(cleanPrompt('# Files\nnoise\n## My request for Codex:\nFix it'), 'Fix it');
    assert.equal(cleanPrompt('<command-name>/clear</command-name>'), '');
    assert.equal(redact('key sk-abcdefghijklmnop1234 end'), 'key [redacted key] end');
    assert.equal(searchQuery('it\'s "a" OR b*'), '"it"* AND "s"* AND "a"* AND "OR"* AND "b"*');
    assert.equal(searchQuery('  *** '), '');
});

test('previews drop Markdown, including links cut off by the preview', () => {
    assert.equal(plainPreview('I updated the [Guard note](</Users/me/Guard.md>) and **kept** `v1`'), 'I updated the Guard note and kept v1');
    assert.equal(plainPreview('…see the [Guard note](</Users/me/Docu…'), '…see the Guard note');
    assert.equal(plainPreview('…Guard note](</Users/me/Guard.md>) is\n\n## Done'), '…Guard note is Done');
    assert.equal(plainPreview('fix issue #42 in a[0]'), 'fix issue #42 in a[0]');
});
