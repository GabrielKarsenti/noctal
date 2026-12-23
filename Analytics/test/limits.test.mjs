import assert from 'node:assert/strict';
import { test } from 'node:test';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

test('checking only the limits keeps the last known numbers when nobody answers', () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'noctal-limits-'));
    try {
        const files = { 'account.json': '{"limits":{},"updatedAt":1}', 'claude-limits.json': '{"usage":{"five_hour":{"utilization":5}},"updatedAt":1}' };
        for (const [name, text] of Object.entries(files)) fs.writeFileSync(path.join(root, name), text);
        const out = execFileSync(process.execPath, ['--disable-warning=ExperimentalWarning', new URL('../collector.mjs', import.meta.url).pathname, 'limits'],
            { env: { ...process.env, AI_USAGE_DATA_DIR: root, NOCTAL_OFFLINE: '1' }, encoding: 'utf8' });
        assert.deepEqual(JSON.parse(out), { codex: false, claude: false });
        for (const [name, text] of Object.entries(files)) assert.equal(fs.readFileSync(path.join(root, name), 'utf8'), text);
        assert.deepEqual(fs.readdirSync(root).filter(x => x.endsWith('.tmp')), []);
    } finally { fs.rmSync(root, { recursive: true }); }
});
