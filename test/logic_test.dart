import 'package:flutter_test/flutter_test.dart';
import 'package:med_remind/logic.dart';

Medicine med(String id, List<String> times, {DateTime? from}) => Medicine(
    id: id, name: id, times: times, activeFrom: from ?? DateTime(2000));

void main() {
  test('parseTime accepts only valid HH:mm', () {
    expect(parseTime('08:05'), (h: 8, m: 5));
    expect(parseTime('23:59'), (h: 23, m: 59));
    expect(parseTime('24:00'), isNull);
    expect(parseTime('8:05'), isNull);
    expect(parseTime(''), isNull);
  });

  test('doseId is zero padded and stable', () {
    expect(doseId('abc', DateTime(2026, 1, 2, 3, 4)), 'abc_20260102_0304');
  });

  test('dosesBetween spans days, sorts, skips bad and duplicate times', () {
    final meds = [
      med('a', ['20:00', '08:00', '08:00', 'bad']),
      med('b', ['09:30'])
    ];
    final d = dosesBetween(meds, DateTime(2026, 1, 1, 10), DateTime(2026, 1, 2, 10));
    expect(d.map((x) => x.id).toList(),
        ['a_20260101_2000', 'a_20260102_0800', 'b_20260102_0930']);
  });

  test('dosesBetween respects activeFrom', () {
    final meds = [med('a', ['08:00', '20:00'], from: DateTime(2026, 1, 1, 12))];
    final d = dosesBetween(meds, DateTime(2026, 1, 1), DateTime(2026, 1, 2));
    expect(d.map((x) => x.id), ['a_20260101_2000']);
  });

  test('dosesBetween handles month end', () {
    final d = dosesBetween([med('a', ['07:00'])], DateTime(2026, 1, 31, 8),
        DateTime(2026, 2, 2));
    expect(d.map((x) => x.id), ['a_20260201_0700']);
  });

  test('groupBySlot merges same minute', () {
    final d = dosesBetween([med('a', ['08:00']), med('b', ['08:00'])],
        DateTime(2026, 1, 1), DateTime(2026, 1, 2));
    final g = groupBySlot(d);
    expect(g.length, 1);
    expect(g.values.first.length, 2);
  });

  test('alarmIdFor fits 32 bits and differs per minute', () {
    final a = alarmIdFor(DateTime(2030, 1, 1, 8));
    expect(a < 0x7fffffff, isTrue);
    expect(alarmIdFor(DateTime(2030, 1, 1, 8, 1)), a + 1);
  });

  test('formatTime', () {
    expect(formatTime('00:00'), '12:00 AM');
    expect(formatTime('12:30'), '12:30 PM');
    expect(formatTime('20:05'), '8:05 PM');
  });

  test('summarize counts late-unlogged as missed', () {
    final d = dosesBetween([med('a', ['08:00', '12:00', '20:00'])],
        DateTime(2026, 1, 1), DateTime(2026, 1, 2));
    final s = summarize(d.where((x) => x.due.hour < 21).toList(),
        {'a_20260101_0800': 'taken'}, DateTime(2026, 1, 1, 20, 10));
    expect(s, (taken: 1, missed: 1, pending: 1));
  });
}
