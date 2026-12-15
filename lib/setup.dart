import 'package:alarm/alarm.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'parent.dart';

const _fullScreen = MethodChannel('dawai/fullscreen');

Future<bool> _canFullScreen() async =>
    await _fullScreen.invokeMethod<bool>('canUse') ?? true;

/// What the parent phone needs for alarms to ring. Each check is cheap.
Future<List<String>> missingSetup() async {
  final missing = <String>[];
  if (!await Permission.notification.isGranted) missing.add('notifications');
  if (!await Permission.scheduleExactAlarm.isGranted) missing.add('exact alarms');
  if (!await _canFullScreen()) missing.add('full-screen alarms');
  return missing;
}

/// Red banner on the parent home screen while anything is missing.
class SetupBanner extends StatefulWidget {
  const SetupBanner({super.key});
  @override
  State<SetupBanner> createState() => _SetupBannerState();
}

class _SetupBannerState extends State<SetupBanner> with WidgetsBindingObserver {
  List<String> _missing = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    final m = await missingSetup();
    if (mounted) setState(() => _missing = m);
  }

  @override
  Widget build(BuildContext context) => _missing.isEmpty
      ? const SizedBox.shrink()
      : MaterialBanner(
          backgroundColor: Colors.red.shade100,
          content: Text('Alarms may not ring. Missing: ${_missing.join(', ')}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const SetupScreen())),
              child: const Text('Fix'),
            ),
          ],
        );
}

const _brandSteps = {
  'Xiaomi / Redmi / POCO': [
    'Settings > Apps > Manage apps > Dawai Reminder > Autostart: ON',
    'Same screen > Battery saver: No restrictions',
    'Open recent apps, long-press Dawai Reminder, tap the lock icon',
  ],
  'Realme / OPPO / OnePlus': [
    'Settings > Apps > Dawai Reminder > Battery usage: allow background activity and auto launch',
    'Settings > Battery > More settings: turn off "Optimise battery use" for Dawai Reminder',
    'Open recent apps, pull down on Dawai Reminder (or tap the menu) to lock it',
  ],
  'Samsung': [
    'Settings > Apps > Dawai Reminder > Battery: Unrestricted',
    'Settings > Battery > Background usage limits: add Dawai Reminder to "Never sleeping apps"',
  ],
  'Vivo / iQOO': [
    'Settings > Battery > Background power consumption: allow Dawai Reminder',
    'Settings > Apps > Autostart: allow Dawai Reminder',
  ],
  'Other phones': [
    'Settings > Apps > Dawai Reminder > Battery: Unrestricted / Don\'t optimise',
  ],
};

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> with WidgetsBindingObserver {
  bool? _notif, _exact, _full;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final n = await Permission.notification.isGranted;
    final e = await Permission.scheduleExactAlarm.isGranted;
    final f = await _canFullScreen();
    if (mounted) {
      setState(() {
        _notif = n;
        _exact = e;
        _full = f;
      });
    }
  }

  Future<void> _testAlarm() async {
    await Alarm.set(
      alarmSettings: medicineAlarm(
        id: testAlarmId,
        at: DateTime.now().add(const Duration(minutes: 1)),
        title: 'Test alarm',
        body: 'Dawai Reminder test',
        payload: '{"test":true,"doses":[]}',
      ),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'Test alarm in 1 minute. Lock the phone and wait for it to ring.')));
  }

  Widget _step(String title, bool? ok, VoidCallback fix) => ListTile(
        leading: Icon(ok == true ? Icons.check_circle : Icons.error,
            color: ok == true ? Colors.green : Colors.red),
        title: Text(title),
        trailing: ok == true
            ? null
            : FilledButton(onPressed: fix, child: const Text('Allow')),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Phone setup')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
                'Do these once on your parent\'s phone so alarms always ring.',
                style: TextStyle(fontSize: 16)),
            _step('Notifications', _notif,
                () => Permission.notification.request().then((_) => _refresh())),
            _step('Exact alarms', _exact,
                () => Permission.scheduleExactAlarm.request().then((_) => _refresh())),
            _step('Full-screen alarms', _full,
                () => _fullScreen.invokeMethod('openSettings')),
            const Divider(height: 32),
            const Text('Stop the phone from killing alarms',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const Text('Find the phone brand and follow its steps. '
                'Menu names differ a little between versions.'),
            for (final e in _brandSteps.entries)
              ExpansionTile(
                title: Text(e.key),
                children: [
                  for (final (i, s) in e.value.indexed)
                    ListTile(dense: true, title: Text('${i + 1}. $s')),
                ],
              ),
            OutlinedButton(
                onPressed: openAppSettings,
                child: const Text('Open this app\'s settings')),
            const Divider(height: 32),
            FilledButton.icon(
              onPressed: _testAlarm,
              icon: const Icon(Icons.alarm),
              label: const Text('Test: ring in 1 minute'),
            ),
            const SizedBox(height: 8),
            const Text(
                'Then lock the phone. If it does not ring with the screen locked, '
                'repeat the brand steps above.',
                style: TextStyle(color: Colors.grey)),
          ],
        ),
      );
}
