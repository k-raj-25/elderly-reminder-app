// Runs on a real phone or in Firebase Test Lab:
//   flutter test integration_test/alarm_test.dart -d <device>
// Checks the part that breaks on aggressive phones: a scheduled alarm rings
// on time and stops when asked. No Firebase needed.
import 'package:alarm/alarm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:med_remind/parent.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('scheduled medicine alarm rings, then stops', (tester) async {
    await Alarm.init();
    await Alarm.stopAll();
    const id = 42;
    final at = DateTime.now().add(const Duration(seconds: 10));
    expect(
      await Alarm.set(
        alarmSettings: medicineAlarm(
            id: id, at: at, title: 'Test', body: 'Test', payload: '{}'),
      ),
      isTrue,
    );

    // Allow some slack: exact alarms can fire a few seconds late.
    final deadline = at.add(const Duration(seconds: 20));
    var rang = false;
    while (DateTime.now().isBefore(deadline)) {
      if (await Alarm.isRinging(id)) {
        rang = true;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect(rang, isTrue, reason: 'alarm did not ring within 20 s of its time');
    expect(DateTime.now().isAfter(at.subtract(const Duration(seconds: 1))), isTrue,
        reason: 'alarm rang early');

    await Alarm.stop(id);
    expect(await Alarm.isRinging(id), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
