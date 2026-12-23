import assert from 'node:assert/strict';
import { test } from 'node:test';
import { buildUsageSummary } from '../usage-summary.mjs';

test('reports each allowance and keeps the Eastern day separate from delayed account usage', () => {
    const now = Date.parse('2026-11-12T02:00:00Z');
    const account = {
        limits: { rateLimitsByLimitId: { codex: {
            limitId: 'codex', planType: 'pro',
            primary: { windowDurationMins: 300, usedPercent: 23.5, resetsAt: 1794452400 },
            secondary: { windowDurationMins: 10080, usedPercent: 18 },
        } } },
        usage: { dailyUsageBuckets: [{ startDate: '2026-11-10', tokens: 80 }] },
    };
    const chats = [{ events: [
        { at: Date.parse('2026-11-11T04:59:00Z'), total: 100 },
        { at: Date.parse('2026-11-11T05:00:00Z'), total: 20 },
        { at: Date.parse('2026-11-12T00:00:00Z'), total: 30 },
    ] }];
    const summary = buildUsageSummary(account, null, chats, now);
    assert.equal(summary.day, '2026-11-11');
    assert.deepEqual(summary.allowances.map(window => [window.label, window.remaining]), [
        ['5-hour allowance', 76.5], ['Weekly allowance', 82],
    ]);
    assert.equal(summary.today.localTokens, 50);
    assert.equal(summary.today.accountTokens, null);
    assert.deepEqual(summary.today.lastReported, { startDate: '2026-11-10', tokens: 80 });
});

import { windowEstimate, buildClaudeSummary } from '../usage-summary.mjs';

test('estimates tokens and chats left in proportion to the share used', () => {
    const now = Date.parse('2026-11-15T20:00:00Z');
    const resetsAt = Math.floor(Date.parse('2026-11-15T22:00:00Z') / 1000); // 5h window began 17:00
    const chats = [
        { events: [{ at: Date.parse('2026-11-15T18:00:00Z'), total: 300 }, { at: Date.parse('2026-11-15T16:00:00Z'), total: 999 }] },
        { events: [{ at: Date.parse('2026-11-15T19:00:00Z'), total: 100 }] },
        { missing: true, events: [] },
    ];
    assert.deepEqual(windowEstimate(chats, 300, resetsAt, 40, now), { windowTokens: 400, windowChats: 2, estTokensLeft: 600, estChatsLeft: 3 });
    assert.equal(windowEstimate(chats, 300, resetsAt, 0, now).estTokensLeft, null);
    assert.equal(windowEstimate(chats, 300, resetsAt, 100, now).estTokensLeft, 0);
});

test('builds Claude 5-hour and weekly limits and falls back to rolling usage', () => {
    const now = Date.parse('2026-11-15T20:00:00Z');
    const sessions = [{ events: [{ at: Date.parse('2026-11-15T19:00:00Z'), total: 50 }] }];
    const limits = { plan: 'max', usage: {
        five_hour: { utilization: 25, resets_at: '2026-11-15T22:00:00Z' },
        seven_day: { utilization: 10, resets_at: '2026-11-20T00:00:00Z' },
    } };
    const summary = buildClaudeSummary(limits, null, sessions, now);
    assert.deepEqual(summary.allowances.map(a => [a.label, a.remaining, a.estTokensLeft]), [['5-hour limit', 75, 150], ['Weekly limit', 90, 450]]);
    assert.equal(summary.today.localTokens, 50);
    const offline = buildClaudeSummary(null, 'not connected', sessions, now);
    assert.equal(offline.allowances.length, 0);
    assert.deepEqual(offline.rolling, { fiveHour: 50, week: 50 });
    assert.equal(offline.accountStale, true);
});
