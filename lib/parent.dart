import 'dart:async';
import 'dart:convert';

import 'package:alarm/alarm.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'logic.dart';
import 'main.dart';
import 'setup.dart';

const _strings = {
  'hi': {
    'time': 'दवाई का समय',
    'taken': 'दवाई ले ली ✓',
    'today': 'आज की दवाइयाँ',
    'speak': 'दवाई का समय हो गया है। कृपया यह दवाई लीजिए:',
    'done': 'ले ली',
    'missed': 'छूट गई',
  },
  'en': {
    'time': 'Medicine time',
    'taken': 'I have taken it ✓',
    'today': "Today's medicines",
    'speak': 'It is time for your medicine. Please take:',
    'done': 'Taken',
    'missed': 'Missed',
  },
};
String tr(String lang, String key) => (_strings[lang] ?? _strings['en']!)[key]!;

/// Test alarms from the setup screen use this id; real ids are minutes since
/// epoch, which are far larger.
const testAlarmId = 1;

class ParentJoinScreen extends StatefulWidget {
  const ParentJoinScreen({super.key, required this.uid});
  final String uid;
  @override
  State<ParentJoinScreen> createState() => _ParentJoinScreenState();
}

class _ParentJoinScreenState extends State<ParentJoinScreen> {
  final _code = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _join() async {
    final code = _code.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      showError(context, 'Enter the 6-digit code from your phone');
      return;
    }
    setState(() => _busy = true);
    try {
      final c = await db.collection('pairCodes').doc(code).get();
      final expires = (c.data()?['expiresAt'] as Timestamp?)?.toDate();
      if (!c.exists || expires == null || DateTime.now().isAfter(expires)) {
        throw 'Code not found or expired. Get a new code on your phone.';
      }
      final pairId = c.data()!['pairId'] as String;
      // Rules accept this only if the code is the pair's current code and no
      // parent phone is connected yet.
      await pairDoc(pairId).update({
        'parentUid': widget.uid,
        'joinCode': code,
        'tzOffsetMinutes': DateTime.now().timeZoneOffset.inMinutes,
        'lastSeen': FieldValue.serverTimestamp(),
        'joinedAt': FieldValue.serverTimestamp(),
      });
      await userDoc(widget.uid).set({'role': 'parent', 'pairId': pairId});
      if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
    } on FirebaseException catch (e) {
      if (mounted) {
        showError(
            context,
            e.code == 'permission-denied'
                ? 'This code was already used or has expired. Get a new code.'
                : e.message ?? e.code);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text("Set up parent's phone")),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text(
                'On your own phone, open Dawai Reminder and go to the '
                '"Parent\'s phone" tab to see the code.'),
            const SizedBox(height: 24),
            TextField(
              controller: _code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 36, letterSpacing: 8),
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(
                  labelText: '6-digit code', border: OutlineInputBorder()),
              onSubmitted: (_) => _join(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _join,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_busy ? 'Connecting…' : 'Connect'),
              ),
            ),
          ],
        ),
      );
}

class ParentHome extends StatefulWidget {
  const ParentHome({super.key, required this.pairId});
  final String pairId;
  @override
  State<ParentHome> createState() => _ParentHomeState();
}

class _ParentHomeState extends State<ParentHome> {
  final _subs = <StreamSubscription<Object?>>[];
  Timer? _tick;
  List<Medicine> _meds = [];
  Map<String, dynamic>? _pair;
  String get _lang => (_pair?['language'] as String?) ?? 'hi';
  int? _showingAlarmId;
  Future<void> _sync = Future.value();

  @override
  void initState() {
    super.initState();
    final pair = pairDoc(widget.pairId);
    pair
        .update({'lastSeen': FieldValue.serverTimestamp()})
        .catchError((_) {}); // Offline: fine, it is only a heartbeat.
    _subs.add(pair.snapshots().listen((s) {
      setState(() => _pair = s.data());
      _schedule();
    }, onError: (Object e) {
      // After the child disconnects this phone, rules deny reading the pair.
      if (e is FirebaseException && e.code == 'permission-denied') {
        setState(() => _pair = {'parentUid': null});
        _schedule();
      }
    }));
    _subs.add(pair.collection('medicines').snapshots().listen((s) {
      setState(() => _meds = [
            for (final d in s.docs) Medicine.fromMap(d.id, d.data())
          ]);
      _schedule();
    }, onError: (Object e) => debugPrint('medicines: $e')));
    // Deferred so a ring that is already active at startup is not pushed
    // while the first frame is still building.
    _subs.add(Alarm.ringing.listen((_) => Future(_showRinging)));
    // Every minute: refresh "missed" labels and stop alarms past the limit.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _tick?.cancel();
    super.dispose();
  }

  bool get _disconnected =>
      _pair != null && _pair!['parentUid'] != userUidOrNull();

  /// Serialized: the alarm plugin crashes on concurrent set/stop.
  void _schedule() {
    _sync = _sync.then((_) => _syncAlarms()).catchError((Object e) {
      debugPrint('alarm sync failed: $e');
    });
  }

  Future<void> _syncAlarms() async {
    if (_pair == null) return;
    if (_disconnected) {
      await Alarm.stopAll();
      return;
    }
    final now = DateTime.now();
    final slots = groupBySlot(dosesBetween(
        _meds, now.add(const Duration(seconds: 20)), now.add(scheduleAhead)));
    final want = {
      for (final e in slots.entries)
        alarmIdFor(e.key): _alarmFor(e.key, e.value),
    };
    for (final a in await Alarm.getAlarms()) {
      final ringing = await Alarm.isRinging(a.id);
      final expired = now.isAfter(a.dateTime.add(ringLimit));
      if (ringing && !expired) continue;
      // Not in `want` only because it is about to ring: leave it alone.
      final imminent = a.dateTime.isAfter(now) &&
          a.dateTime.isBefore(now.add(const Duration(seconds: 20)));
      if (imminent) continue;
      if (a.id == testAlarmId && !ringing) continue;
      if (!want.containsKey(a.id) || want[a.id]!.payload != a.payload) {
        await Alarm.stop(a.id);
      }
    }
    final have = {for (final a in await Alarm.getAlarms()) a.id};
    for (final e in want.entries) {
      if (!have.contains(e.key)) await Alarm.set(alarmSettings: e.value);
    }
  }

  AlarmSettings _alarmFor(DateTime slot, List<Dose> doses) {
    final names = doses.map((d) => d.med.name).join(', ');
    return medicineAlarm(
      id: alarmIdFor(slot),
      at: slot,
      title: tr(_lang, 'time'),
      body: names,
      payload: jsonEncode({
        'lang': _lang,
        'doses': [
          for (final d in doses)
            {
              'id': d.id,
              'medId': d.med.id,
              'name': d.med.name,
              'due': d.due.toIso8601String()
            }
        ],
      }),
    );
  }

  Future<void> _showRinging() async {
    if (!mounted || _showingAlarmId != null) return;
    final ringing = Alarm.ringing.value.alarms.toList()
      ..sort((a, b) => a.dateTime.compareTo(b.dateTime));
    if (ringing.isEmpty) return;
    final alarm = ringing.first;
    _showingAlarmId = alarm.id;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          RingScreen(alarm: alarm, pairId: widget.pairId, lang: _lang),
    ));
    _showingAlarmId = null;
    _schedule();
    _showRinging(); // Another alarm may be queued behind this one.
  }

  @override
  Widget build(BuildContext context) {
    final lang = _lang;
    if (_disconnected) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('This phone was disconnected by your child.',
                  textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => userDoc(userUidOrNull()!).delete(),
                child: const Text('Set up again'),
              ),
            ]),
          ),
        ),
      );
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final todays = dosesBetween(_meds, today, today.add(const Duration(days: 1)));
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(lang, 'today'), style: const TextStyle(fontSize: 26)),
        actions: [
          IconButton(
            tooltip: 'Phone setup',
            icon: const Icon(Icons.settings),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const SetupScreen())),
          ),
        ],
      ),
      body: Column(children: [
        const SetupBanner(),
        Expanded(
          child: StreamBuilder(
            stream: pairDoc(widget.pairId)
                .collection('doses')
                .where('dueAt',
                    isGreaterThanOrEqualTo: Timestamp.fromDate(today))
                .snapshots(),
            builder: (context, snap) {
              final status = {
                for (final d in snap.data?.docs ?? const [])
                  d.id: d.data()['status'] as String?
              };
              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final d in todays)
                    Card(
                      child: ListTile(
                        contentPadding: const EdgeInsets.all(12),
                        leading: PillPhoto(d.med.photo, size: 64),
                        title: Text(d.med.name,
                            style: const TextStyle(fontSize: 24)),
                        subtitle: Text(formatDateTime(d.due),
                            style: const TextStyle(fontSize: 20)),
                        trailing: status[d.id] == 'taken'
                            ? Text(tr(lang, 'done'),
                                style: const TextStyle(
                                    fontSize: 20, color: Colors.green))
                            : now.isAfter(d.due.add(ringLimit))
                                ? Text(tr(lang, 'missed'),
                                    style: const TextStyle(
                                        fontSize: 20, color: Colors.red))
                                : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ]),
    );
  }
}

String? userUidOrNull() => FirebaseAuth.instance.currentUser?.uid;

AlarmSettings medicineAlarm({
  required int id,
  required DateTime at,
  required String title,
  required String body,
  required String payload,
}) =>
    AlarmSettings(
      id: id,
      dateTime: at,
      assetAudioPath: 'assets/alarm.wav',
      loopAudio: true,
      vibrate: true,
      // Elderly users often keep volume low; enforce full alarm volume.
      volumeSettings: const VolumeSettings.fixed(volume: 1, volumeEnforced: true),
      notificationSettings: NotificationSettings(
        title: title,
        body: body,
        stopButton: 'Stop',
        androidStopAlarmOnDismiss: false,
      ),
      androidFullScreenIntent: true,
      androidStopAlarmOnTermination: false,
      // A phone switched on within the ring window still rings.
      androidStaleAfter: ringLimit,
      payload: payload,
    );

class PillPhoto extends StatelessWidget {
  const PillPhoto(this.base64, {super.key, required this.size});
  final String? base64;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: base64 == null
            ? Icon(Icons.medication, size: size * 0.8)
            : ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.memory(base64Decode(base64!), fit: BoxFit.cover),
              ),
      );
}

class RingScreen extends StatefulWidget {
  const RingScreen({
    super.key,
    required this.alarm,
    required this.pairId,
    required this.lang,
  });
  final AlarmSettings alarm;
  final String pairId;
  final String lang;

  @override
  State<RingScreen> createState() => _RingScreenState();
}

class _RingScreenState extends State<RingScreen> {
  final _tts = FlutterTts();
  StreamSubscription<Object?>? _ringSub;
  Timer? _speakTimer, _limitTimer;
  late final List<Map<String, dynamic>> _doses;
  late final String _lang;
  late final bool _isTest;

  @override
  void initState() {
    super.initState();
    final p = jsonDecode(widget.alarm.payload ?? '{}') as Map<String, dynamic>;
    _isTest = p['test'] == true;
    _lang = (p['lang'] as String?) ?? widget.lang;
    _doses = List<Map<String, dynamic>>.from((p['doses'] as List?) ?? const []);

    // Close when the alarm stops another way (notification Stop button).
    _ringSub = Alarm.ringing.listen((set) {
      if (!set.containsId(widget.alarm.id) && mounted) Navigator.pop(context);
    });
    final left = widget.alarm.dateTime.add(ringLimit).difference(DateTime.now());
    _limitTimer = Timer(left.isNegative ? Duration.zero : left,
        () => Alarm.stop(widget.alarm.id));
    _startVoice();
  }

  Future<void> _startVoice() async {
    try {
      // Returns bool or 1/0 depending on platform.
      final hiAvailable = await _tts.isLanguageAvailable('hi-IN');
      final hindi = _lang == 'hi' && (hiAvailable == true || hiAvailable == 1);
      await _tts.setLanguage(hindi ? 'hi-IN' : 'en-IN');
      await _tts.setSpeechRate(0.4);
      await _tts.setVolume(1);
      final names = _doses.map((d) => d['name']).join(', ');
      final text = '${tr(hindi ? 'hi' : 'en', 'speak')} $names';
      Future<void> say() => _tts.speak(text);
      await say();
      _speakTimer = Timer.periodic(const Duration(seconds: 20), (_) => say());
    } catch (e) {
      debugPrint('tts failed: $e'); // The alarm sound still plays.
    }
  }

  @override
  void dispose() {
    _ringSub?.cancel();
    _speakTimer?.cancel();
    _limitTimer?.cancel();
    _tts.stop();
    super.dispose();
  }

  void _taken() {
    if (!_isTest) {
      final batch = db.batch();
      for (final d in _doses) {
        batch.set(
          pairDoc(widget.pairId).collection('doses').doc(d['id'] as String),
          {
            'medId': d['medId'],
            'medName': d['name'],
            'dueAt': Timestamp.fromDate(DateTime.parse(d['due'] as String)),
            'status': 'taken',
            'takenAt': FieldValue.serverTimestamp(),
          },
        );
      }
      // Not awaited: offline, the write is queued and syncs later, and the
      // future would only finish when the server answers.
      batch.commit().catchError((Object e) => debugPrint('log failed: $e'));
    }
    Alarm.stop(widget.alarm.id);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
        // Read here, not passed in: at a cold start the list may not be
        // loaded yet when the alarm screen opens.
        stream: pairDoc(widget.pairId).collection('medicines').snapshots(),
        builder: (context, snap) => _build(context, {
          for (final d in snap.data?.docs ?? const [])
            d.id: Medicine.fromMap(d.id, d.data())
        }),
      );

  Widget _build(BuildContext context, Map<String, Medicine> medsById) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: const Color(0xFFFFF3E0),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr(_lang, 'time'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 36, fontWeight: FontWeight.bold)),
                Text(formatDateTime(widget.alarm.dateTime),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 24)),
                const SizedBox(height: 16),
                Expanded(
                  child: ListView(children: [
                    if (_isTest)
                      const Text('Test alarm: it works!',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 28)),
                    for (final d in _doses)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Column(children: [
                          PillPhoto(medsById[d['medId']]?.photo, size: 180),
                          const SizedBox(height: 8),
                          Text(d['name'] as String,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 34, fontWeight: FontWeight.bold)),
                          if ((medsById[d['medId']]?.note ?? '').isNotEmpty)
                            Text(medsById[d['medId']]!.note,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 24)),
                        ]),
                      ),
                  ]),
                ),
                SizedBox(
                  height: 120,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(24))),
                    onPressed: _taken,
                    child: Text(tr(_lang, 'taken'),
                        style: const TextStyle(fontSize: 34)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
