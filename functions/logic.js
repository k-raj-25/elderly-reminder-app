// Mirrors lib/logic.dart (doseId, dosesBetween). Change both together.
const RING_LIMIT_MS = 30 * 60 * 1000;

const two = (n) => String(n).padStart(2, '0');

function parseTime(s) {
  const m = /^(\d{2}):(\d{2})$/.exec(s ?? '');
  if (!m) return null;
  const h = +m[1], mi = +m[2];
  return h > 23 || mi > 59 ? null : { h, m: mi };
}

/**
 * Doses due in [fromMs, toMs) for medicines on a phone at UTC+offsetMin.
 * meds: [{id, name, times: ["HH:mm"], activeFromMs}]
 */
function dosesBetween(meds, fromMs, toMs, offsetMin) {
  const off = offsetMin * 60000;
  const out = [];
  // Walk local calendar days; Date.UTC on shifted time gives local fields.
  const start = new Date(fromMs + off);
  for (let d = Date.UTC(start.getUTCFullYear(), start.getUTCMonth(), start.getUTCDate());
    d - off < toMs; d += 86400000) {
    const day = new Date(d);
    for (const med of meds) {
      for (const t of new Set(med.times ?? [])) {
        const p = parseTime(t);
        if (!p) continue;
        const dueMs = d + (p.h * 60 + p.m) * 60000 - off;
        if (dueMs < fromMs || dueMs >= toMs || dueMs < (med.activeFromMs ?? 0)) continue;
        const id = `${med.id}_${day.getUTCFullYear()}${two(day.getUTCMonth() + 1)}${two(day.getUTCDate())}_${two(p.h)}${two(p.m)}`;
        out.push({ id, medId: med.id, medName: med.name, dueMs, time: `${two(p.h)}:${two(p.m)}` });
      }
    }
  }
  return out.sort((a, b) => a.dueMs - b.dueMs);
}

/** Start of the local day containing nowMs, as epoch ms. */
function localDayStart(nowMs, offsetMin) {
  const off = offsetMin * 60000;
  const l = new Date(nowMs + off);
  return Date.UTC(l.getUTCFullYear(), l.getUTCMonth(), l.getUTCDate()) - off;
}

function formatTime(hhmm) {
  const p = parseTime(hhmm);
  if (!p) return hhmm;
  return `${p.h % 12 || 12}:${two(p.m)} ${p.h < 12 ? 'AM' : 'PM'}`;
}

module.exports = { RING_LIMIT_MS, parseTime, dosesBetween, localDayStart, formatTime };
