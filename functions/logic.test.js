const test = require('node:test');
const assert = require('node:assert');
const { dosesBetween, localDayStart, formatTime } = require('./logic');

const IST = 330;
const istMs = (y, mo, d, h, mi) => Date.UTC(y, mo - 1, d, h, mi) - IST * 60000;

test('dose ids match the Dart format and local IST days', () => {
  const meds = [{ id: 'a', name: 'A', times: ['08:00', '20:00', '08:00', 'x'] }];
  const d = dosesBetween(meds, istMs(2026, 1, 1, 10, 0), istMs(2026, 1, 2, 10, 0), IST);
  assert.deepStrictEqual(d.map((x) => x.id), ['a_20260101_2000', 'a_20260102_0800']);
  assert.strictEqual(d[0].dueMs, istMs(2026, 1, 1, 20, 0));
});

test('early-morning IST dose is on the right local date (UTC is previous day)', () => {
  const d = dosesBetween([{ id: 'a', times: ['02:00'] }], istMs(2026, 3, 1, 0, 0), istMs(2026, 3, 2, 0, 0), IST);
  assert.deepStrictEqual(d.map((x) => x.id), ['a_20260301_0200']);
});

test('activeFrom excludes earlier doses', () => {
  const d = dosesBetween([{ id: 'a', times: ['08:00', '20:00'], activeFromMs: istMs(2026, 1, 1, 12, 0) }],
    istMs(2026, 1, 1, 0, 0), istMs(2026, 1, 2, 0, 0), IST);
  assert.deepStrictEqual(d.map((x) => x.id), ['a_20260101_2000']);
});

test('localDayStart', () => {
  assert.strictEqual(localDayStart(istMs(2026, 1, 1, 23, 59), IST), istMs(2026, 1, 1, 0, 0));
  assert.strictEqual(localDayStart(istMs(2026, 1, 2, 0, 1), IST), istMs(2026, 1, 2, 0, 0));
});

test('formatTime', () => {
  assert.strictEqual(formatTime('00:05'), '12:05 AM');
  assert.strictEqual(formatTime('13:00'), '1:00 PM');
});
