const { onSchedule } = require('firebase-functions/v2/scheduler');
const { logger } = require('firebase-functions');
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, Timestamp } = require('firebase-admin/firestore');
const { getMessaging } = require('firebase-admin/messaging');
const { RING_LIMIT_MS, dosesBetween, localDayStart, formatTime } = require('./logic');

initializeApp();
const db = getFirestore();
const REGION = 'asia-south1'; // Mumbai

// Missed checks look back this far so a delayed or failed run catches up.
// Dose docs are created idempotently, so nobody is alerted twice.
const LOOKBACK_MS = 3 * 60 * 60 * 1000;

async function connectedPairs() {
  const snap = await db.collection('pairs').where('parentUid', '!=', null).get();
  // shortcut: reads every pair each run; fine to a few thousand pairs, then
  // shard by pair or schedule per-dose Cloud Tasks instead.
  return Promise.all(snap.docs.map(async (p) => {
    const data = p.data();
    const joinedMs = data.joinedAt?.toMillis?.() ?? 0;
    const meds = await p.ref.collection('medicines').select('name', 'times', 'activeFrom').get();
    return {
      ref: p.ref,
      data,
      offset: data.tzOffsetMinutes ?? 330,
      meds: meds.docs.map((m) => ({
        id: m.id,
        name: m.get('name'),
        times: m.get('times'),
        // No alerts for doses before the parent's phone was connected.
        activeFromMs: Math.max(m.get('activeFrom')?.toMillis?.() ?? 0, joinedMs),
      })),
    };
  }));
}

async function notifyChild(pair, title, body) {
  const childUid = pair.data.childUid;
  const user = await db.collection('users').doc(childUid).get();
  const token = user.get('fcmToken');
  if (!token) return;
  try {
    await getMessaging().send({
      token,
      notification: { title, body },
      android: { priority: 'high', notification: { sound: 'default' } },
    });
  } catch (e) {
    if (e.code === 'messaging/registration-token-not-registered') {
      await user.ref.update({ fcmToken: null });
    } else {
      logger.error('push failed', { pair: pair.ref.id, error: e.message });
    }
  }
}

async function checkPairForMissed(pair, nowMs) {
  const due = dosesBetween(pair.meds, nowMs - RING_LIMIT_MS - LOOKBACK_MS, nowMs - RING_LIMIT_MS, pair.offset);
  const missed = [];
  for (const d of due) {
    try {
      // Fails if the parent already logged it (or we already reported it).
      await pair.ref.collection('doses').doc(d.id).create({
        medId: d.medId, medName: d.medName, dueAt: Timestamp.fromMillis(d.dueMs), status: 'missed',
      });
      missed.push(d);
    } catch (e) {
      if (e.code !== 6) throw e; // 6 = ALREADY_EXISTS
    }
  }
  if (missed.length) {
    const list = missed.map((d) => `${d.medName} (${formatTime(d.time)})`).join(', ');
    await notifyChild(pair, 'Missed medicine', `Your parent has not marked as taken: ${list}`);
  }
  return missed.length;
}

exports.checkMissedDoses = onSchedule({ schedule: 'every 5 minutes', region: REGION }, async () => {
  const nowMs = Date.now();
  const pairs = await connectedPairs();
  let total = 0;
  for (const pair of pairs) {
    try {
      total += await checkPairForMissed(pair, nowMs);
    } catch (e) {
      logger.error('missed check failed', { pair: pair.ref.id, error: e.message });
    }
  }
  logger.info('missed check done', { pairs: pairs.length, missed: total });
});

async function summaryForPair(pair, nowMs) {
  const dayStart = localDayStart(nowMs, pair.offset);
  const due = dosesBetween(pair.meds, dayStart, nowMs, pair.offset);
  if (!due.length) return;
  const logs = await pair.ref.collection('doses').where('dueAt', '>=', Timestamp.fromMillis(dayStart)).get();
  const status = new Map(logs.docs.map((d) => [d.id, d.get('status')]));
  const taken = due.filter((d) => status.get(d.id) === 'taken').length;
  const missed = due.filter((d) => status.get(d.id) !== 'taken' && d.dueMs + RING_LIMIT_MS < nowMs);
  const body = `${taken} of ${due.length} doses taken today.` +
    (missed.length ? ` Missed: ${missed.map((d) => `${d.medName} (${formatTime(d.time)})`).join(', ')}` : ' All done.');
  await notifyChild(pair, 'Daily medicine summary', body);
}

// shortcut: one 9 PM India-time run; per-timezone runs if users go abroad.
exports.dailySummary = onSchedule({ schedule: '0 21 * * *', timeZone: 'Asia/Kolkata', region: REGION }, async () => {
  const nowMs = Date.now();
  for (const pair of await connectedPairs()) {
    try {
      await summaryForPair(pair, nowMs);
    } catch (e) {
      logger.error('summary failed', { pair: pair.ref.id, error: e.message });
    }
  }
});

exports._test = { checkPairForMissed, summaryForPair, connectedPairs };
