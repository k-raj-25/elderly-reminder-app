// Pure scheduling logic. functions/logic.js mirrors doseId and slot rules:
// change both together.

/// A medicine as stored in pairs/{pairId}/medicines/{medId}.
class Medicine {
  Medicine({
    required this.id,
    required this.name,
    required this.times,
    required this.activeFrom,
    this.note = '',
    this.photo,
  });

  final String id;
  final String name;
  final String note;

  /// "HH:mm" in 24h local time.
  final List<String> times;

  /// Doses due before this moment are never alarmed or reported missed,
  /// so adding or editing a medicine at 9 PM does not flag the 8 AM dose.
  final DateTime activeFrom;

  /// Base64 JPEG, small (see medicine edit screen).
  final String? photo;

  static Medicine fromMap(String id, Map<String, dynamic> m) => Medicine(
        id: id,
        name: (m['name'] as String?) ?? '',
        note: (m['note'] as String?) ?? '',
        times: List<String>.from((m['times'] as List?) ?? const []),
        activeFrom: _toDate(m['activeFrom']),
        photo: m['photo'] as String?,
      );

  static DateTime _toDate(Object? v) {
    if (v == null) return DateTime.fromMillisecondsSinceEpoch(0);
    if (v is DateTime) return v;
    // Firestore Timestamp, without importing cloud_firestore here.
    return (v as dynamic).toDate() as DateTime;
  }
}

/// Parses "HH:mm"; returns null for anything else.
({int h, int m})? parseTime(String s) {
  final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(s);
  if (match == null) return null;
  final h = int.parse(match.group(1)!), m = int.parse(match.group(2)!);
  if (h > 23 || m > 59) return null;
  return (h: h, m: m);
}

String _two(int n) => n.toString().padLeft(2, '0');

/// Stable id of one dose: same on the phone and in Cloud Functions.
String doseId(String medId, DateTime localDue) =>
    '${medId}_${localDue.year}${_two(localDue.month)}${_two(localDue.day)}_'
    '${_two(localDue.hour)}${_two(localDue.minute)}';

class Dose {
  Dose(this.med, this.due);
  final Medicine med;
  final DateTime due;
  String get id => doseId(med.id, due);
}

/// All doses due in [from, to), in local time, sorted by time.
List<Dose> dosesBetween(List<Medicine> meds, DateTime from, DateTime to) {
  final out = <Dose>[];
  for (var day = DateTime(from.year, from.month, from.day);
      day.isBefore(to);
      day = DateTime(day.year, day.month, day.day + 1)) {
    for (final med in meds) {
      for (final t in med.times.toSet()) {
        final p = parseTime(t);
        if (p == null) continue;
        final due = DateTime(day.year, day.month, day.day, p.h, p.m);
        if (due.isBefore(from) || !due.isBefore(to)) continue;
        if (due.isBefore(med.activeFrom)) continue;
        out.add(Dose(med, due));
      }
    }
  }
  out.sort((a, b) => a.due.compareTo(b.due));
  return out;
}

/// Doses due at the same minute ring as one alarm.
Map<DateTime, List<Dose>> groupBySlot(List<Dose> doses) {
  final map = <DateTime, List<Dose>>{};
  for (final d in doses) {
    map.putIfAbsent(d.due, () => []).add(d);
  }
  return map;
}

/// Alarm ids must fit in 32 bits; minutes since epoch do until year 6053.
int alarmIdFor(DateTime slot) => slot.millisecondsSinceEpoch ~/ 60000;

/// A ringing alarm stops on its own after this.
const ringLimit = Duration(minutes: 30);

/// How far ahead the parent phone schedules alarms. Every ring reopens the
/// app and reschedules, so this only matters if the app is never opened.
const scheduleAhead = Duration(days: 7);

/// "08:05" -> "8:05 AM".
String formatTime(String hhmm) {
  final p = parseTime(hhmm);
  if (p == null) return hhmm;
  final h12 = p.h % 12 == 0 ? 12 : p.h % 12;
  return '$h12:${_two(p.m)} ${p.h < 12 ? 'AM' : 'PM'}';
}

String formatDateTime(DateTime d) =>
    formatTime('${_two(d.hour)}:${_two(d.minute)}');

/// Taken/missed counts for doses already due, given the status per dose id.
({int taken, int missed, int pending}) summarize(
    List<Dose> due, Map<String, String> statusById, DateTime now) {
  var taken = 0, missed = 0, pending = 0;
  for (final d in due) {
    final s = statusById[d.id];
    if (s == 'taken') {
      taken++;
    } else if (s == 'missed' || now.isAfter(d.due.add(ringLimit))) {
      missed++;
    } else {
      pending++;
    }
  }
  return (taken: taken, missed: missed, pending: pending);
}
