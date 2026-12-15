// Run: firebase emulators:exec --only firestore "node --test test_backend/"
import test from 'node:test';
import fs from 'node:fs';
import { initializeTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, updateDoc, deleteDoc, collection, getDocs, Timestamp, serverTimestamp } from 'firebase/firestore';

const env = await initializeTestEnvironment({
  projectId: 'demo-dawai',
  firestore: { rules: fs.readFileSync('firestore.rules', 'utf8') },
});
const as = (uid) => env.authenticatedContext(uid).firestore();
const later = () => Timestamp.fromMillis(Date.now() + 3600e3);
const earlier = () => Timestamp.fromMillis(Date.now() - 1000);

async function seed({ expired = false, parent = null } = {}) {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, 'pairs/p1'), { childUid: 'kid', parentUid: parent, code: '123456', codeExpiresAt: expired ? earlier() : later(), language: 'hi' });
    await setDoc(doc(db, 'pairCodes/123456'), { pairId: 'p1', expiresAt: later() });
    await setDoc(doc(db, 'pairs/p1/medicines/m1'), { name: 'Metformin', times: ['08:00'] });
  });
}
const join = (db, extra = {}) => updateDoc(doc(db, 'pairs/p1'), { parentUid: 'mom', joinCode: '123456', tzOffsetMinutes: 330, lastSeen: serverTimestamp(), joinedAt: serverTimestamp(), ...extra });

test('child creates pair and code; stranger cannot hijack', async () => {
  await env.clearFirestore();
  const kid = as('kid');
  await assertSucceeds(setDoc(doc(kid, 'pairs/p9'), { childUid: 'kid', parentUid: null }));
  await assertSucceeds(setDoc(doc(kid, 'pairCodes/654321'), { pairId: 'p9', expiresAt: later() }));
  await assertFails(setDoc(doc(kid, 'pairCodes/654321'), { pairId: 'p9', expiresAt: later() })); // no overwrite
  await assertFails(setDoc(doc(as('evil'), 'pairCodes/111111'), { pairId: 'p9', expiresAt: later() }));
  await assertFails(setDoc(doc(as('evil'), 'pairs/p8'), { childUid: 'kid', parentUid: null }));
  await assertFails(getDocs(collection(as('evil'), 'pairCodes')));
  await assertFails(getDoc(doc(as('evil'), 'pairs/p9')));
});

test('parent joins only with current unexpired code, once', async () => {
  await seed();
  await assertFails(join(as('mom'), { joinCode: '000000' }));
  await assertFails(join(as('mom'), { language: 'en' })); // extra field
  await assertSucceeds(join(as('mom')));
  await assertFails(updateDoc(doc(as('evil'), 'pairs/p1'), { parentUid: 'evil', joinCode: '123456' }));
  await seed({ expired: true });
  await assertFails(join(as('mom')));
});

test('connected parent: heartbeat yes, other pair changes no', async () => {
  await seed({ parent: 'mom' });
  const mom = as('mom');
  await assertSucceeds(getDoc(doc(mom, 'pairs/p1')));
  await assertSucceeds(updateDoc(doc(mom, 'pairs/p1'), { lastSeen: serverTimestamp() }));
  await assertFails(updateDoc(doc(mom, 'pairs/p1'), { language: 'en' }));
  await assertFails(updateDoc(doc(mom, 'pairs/p1'), { parentUid: null }));
});

test('child can disconnect parent but not swap in someone else', async () => {
  await seed({ parent: 'mom' });
  const kid = as('kid');
  await assertFails(updateDoc(doc(kid, 'pairs/p1'), { parentUid: 'evil' }));
  await assertFails(updateDoc(doc(kid, 'pairs/p1'), { childUid: 'evil' }));
  await assertSucceeds(updateDoc(doc(kid, 'pairs/p1'), { language: 'en' }));
  await assertSucceeds(updateDoc(doc(kid, 'pairs/p1'), { parentUid: null }));
  await assertFails(getDoc(doc(as('mom'), 'pairs/p1/medicines/m1')));
});

test('medicines: child writes, parent reads, validation', async () => {
  await seed({ parent: 'mom' });
  const kid = as('kid'), mom = as('mom');
  await assertSucceeds(setDoc(doc(kid, 'pairs/p1/medicines/m2'), { name: 'BP', times: ['09:00'], photo: null }));
  await assertFails(setDoc(doc(kid, 'pairs/p1/medicines/m3'), { name: '', times: ['09:00'] }));
  await assertFails(setDoc(doc(kid, 'pairs/p1/medicines/m3'), { name: 'X', times: [] }));
  await assertFails(setDoc(doc(kid, 'pairs/p1/medicines/m3'), { name: 'X', times: ['09:00'], photo: 'a'.repeat(460000) }));
  await assertSucceeds(getDoc(doc(mom, 'pairs/p1/medicines/m1')));
  await assertFails(setDoc(doc(mom, 'pairs/p1/medicines/m1'), { name: 'Y', times: ['09:00'] }));
  await assertFails(getDoc(doc(as('evil'), 'pairs/p1/medicines/m1')));
  await assertSucceeds(deleteDoc(doc(kid, 'pairs/p1/medicines/m2')));
});

test('doses: only parent logs taken', async () => {
  await seed({ parent: 'mom' });
  const log = { medId: 'm1', medName: 'Metformin', dueAt: Timestamp.now(), status: 'taken', takenAt: serverTimestamp() };
  await assertSucceeds(setDoc(doc(as('mom'), 'pairs/p1/doses/m1_20260101_0800'), log));
  await assertFails(setDoc(doc(as('mom'), 'pairs/p1/doses/x'), { ...log, status: 'missed' }));
  await assertFails(setDoc(doc(as('kid'), 'pairs/p1/doses/x'), log));
  await assertSucceeds(getDoc(doc(as('kid'), 'pairs/p1/doses/m1_20260101_0800')));
  await assertFails(getDoc(doc(as('evil'), 'pairs/p1/doses/m1_20260101_0800')));
});

test('users: own doc only, valid role', async () => {
  await env.clearFirestore();
  await assertSucceeds(setDoc(doc(as('a'), 'users/a'), { role: 'child', pairId: 'p1' }));
  await assertFails(setDoc(doc(as('a'), 'users/b'), { role: 'child', pairId: 'p1' }));
  await assertFails(setDoc(doc(as('a'), 'users/a'), { role: 'admin', pairId: 'p1' }));
  await assertSucceeds(updateDoc(doc(as('a'), 'users/a'), { fcmToken: 't' }));
  await assertFails(getDoc(doc(as('b'), 'users/a')));
});

test.after(() => env.cleanup());
