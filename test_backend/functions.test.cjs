// Missed-dose job against the Firestore emulator (no real push sent).
process.env.GCLOUD_PROJECT = 'demo-dawai';
const test = require('node:test');
const assert = require('node:assert');
const fns = require('../functions/index.js');
const { Timestamp, getFirestore } = require(require.resolve('firebase-admin/firestore', { paths: [`${__dirname}/../functions`] }));
const db = getFirestore();

const IST = 330;
const two = (n) => String(n).padStart(2, '0');
function istHHmm(ms) { const d = new Date(ms + IST * 60000); return `${two(d.getUTCHours())}:${two(d.getUTCMinutes())}`; }

test('missed dose is recorded once; taken dose is not', async () => {
  const now = Date.now();
  const due = now - 40 * 60000; // 40 min ago: past the 30-min ring limit
  const t = istHHmm(due);
  const pairRef = db.collection('pairs').doc('pf');
  await pairRef.set({ childUid: 'kid', parentUid: 'mom', tzOffsetMinutes: IST, joinedAt: Timestamp.fromMillis(now - 86400e3) });
  await pairRef.collection('medicines').doc('a').set({ name: 'A', times: [t], activeFrom: Timestamp.fromMillis(now - 86400e3) });
  await pairRef.collection('medicines').doc('b').set({ name: 'B', times: [t], activeFrom: Timestamp.fromMillis(now - 86400e3) });
  await pairRef.collection('medicines').doc('c').set({ name: 'C', times: [t], activeFrom: Timestamp.fromMillis(now - 60000) }); // added just now
  const { connectedPairs, checkPairForMissed } = fns._test;
  const pair = (await connectedPairs()).find((p) => p.ref.id === 'pf');
  const takenId = (await pairRef.collection('doses').get()).size; // 0
  assert.strictEqual(takenId, 0);
  // Parent took B.
  const { dosesBetween } = require('../functions/logic');
  const bDose = dosesBetween(pair.meds.filter((m) => m.id === 'b'), now - 3600e3, now, IST)[0];
  await pairRef.collection('doses').doc(bDose.id).set({ status: 'taken' });
  assert.strictEqual(await checkPairForMissed(pair, now), 1);
  assert.strictEqual(await checkPairForMissed(pair, now), 0); // idempotent
  const docs = await pairRef.collection('doses').get();
  const st = Object.fromEntries(docs.docs.map((d) => [d.id.split('_')[0], d.get('status')]));
  assert.deepStrictEqual(st, { a: 'missed', b: 'taken' });
});

test('dose 20 minutes ago is still ringing, not missed', async () => {
  const now = Date.now();
  const pairRef = db.collection('pairs').doc('pg');
  await pairRef.set({ childUid: 'kid', parentUid: 'mom', tzOffsetMinutes: IST });
  await pairRef.collection('medicines').doc('a').set({ name: 'A', times: [istHHmm(now - 20 * 60000)] });
  const pair = (await fns._test.connectedPairs()).find((p) => p.ref.id === 'pg');
  assert.strictEqual(await fns._test.checkPairForMissed(pair, now), 0);
});
