import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'logic.dart';
import 'main.dart';

const codeValidFor = Duration(hours: 24);

String _newCode() => (100000 + Random.secure().nextInt(900000)).toString();

/// Creates a pairing code for [pairId]. Codes are unique doc ids, so a
/// collision fails the create (rules forbid overwriting) and we retry.
Future<String> _issueCode(String pairId) async {
  for (var i = 0; i < 5; i++) {
    final code = _newCode();
    final expires = Timestamp.fromDate(DateTime.now().add(codeValidFor));
    try {
      await db
          .collection('pairCodes')
          .doc(code)
          .set({'pairId': pairId, 'expiresAt': expires});
      await pairDoc(pairId).update({'code': code, 'codeExpiresAt': expires});
      return code;
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
    }
  }
  throw Exception('Could not create a pairing code, please try again');
}

Future<void> createPairAsChild(BuildContext context, String uid) async {
  try {
    final pair = db.collection('pairs').doc();
    await pair.set({
      'childUid': uid,
      'parentUid': null,
      'language': 'hi',
      'tzOffsetMinutes': DateTime.now().timeZoneOffset.inMinutes,
      'createdAt': FieldValue.serverTimestamp(),
    });
    await _issueCode(pair.id);
    await userDoc(uid).set({'role': 'child', 'pairId': pair.id});
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

class ChildHome extends StatefulWidget {
  const ChildHome({super.key, required this.uid, required this.pairId});
  final String uid, pairId;
  @override
  State<ChildHome> createState() => _ChildHomeState();
}

class _ChildHomeState extends State<ChildHome> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _setUpPush();
  }

  Future<void> _setUpPush() async {
    final fm = FirebaseMessaging.instance;
    await fm.requestPermission();
    Future<void> save(String? t) async {
      if (t != null) await userDoc(widget.uid).update({'fcmToken': t});
    }

    try {
      await save(await fm.getToken());
    } catch (_) {
      // No network yet; onTokenRefresh or the next launch will save it.
    }
    fm.onTokenRefresh.listen(save);
    FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      if (n == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${n.title ?? ''}\n${n.body ?? ''}'),
        duration: const Duration(seconds: 8),
      ));
    });
  }

  @override
  Widget build(BuildContext context) {
    final pairId = widget.pairId;
    return StreamBuilder(
      stream: pairDoc(pairId).snapshots(),
      builder: (context, pairSnap) {
        final pair = pairSnap.data?.data();
        return StreamBuilder(
          stream: pairDoc(pairId).collection('medicines').snapshots(),
          builder: (context, medSnap) {
            final meds = [
              for (final d in medSnap.data?.docs ?? const [])
                Medicine.fromMap(d.id, d.data())
            ]..sort((a, b) => a.name.compareTo(b.name));
            final pages = [
              _TodayTab(pairId: pairId, meds: meds),
              _MedicinesTab(pairId: pairId, meds: meds),
              _ParentPhoneTab(pairId: pairId, pair: pair),
            ];
            return Scaffold(
              appBar: AppBar(title: const Text('Dawai Reminder')),
              body: pair == null
                  ? const Center(child: CircularProgressIndicator())
                  : pages[_tab],
              floatingActionButton: _tab == 1
                  ? FloatingActionButton.extended(
                      onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                              builder: (_) =>
                                  MedicineEditScreen(pairId: pairId))),
                      icon: const Icon(Icons.add),
                      label: const Text('Add medicine'),
                    )
                  : null,
              bottomNavigationBar: NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                destinations: [
                  const NavigationDestination(
                      icon: Icon(Icons.today), label: 'Today'),
                  const NavigationDestination(
                      icon: Icon(Icons.medication), label: 'Medicines'),
                  NavigationDestination(
                      icon: Badge(
                          isLabelVisible: pair != null && pair['parentUid'] == null,
                          child: const Icon(Icons.phone_android)),
                      label: "Parent's phone"),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _TodayTab extends StatelessWidget {
  const _TodayTab({required this.pairId, required this.meds});
  final String pairId;
  final List<Medicine> meds;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final weekAgo = today.subtract(const Duration(days: 6));
    return StreamBuilder(
      stream: pairDoc(pairId)
          .collection('doses')
          .where('dueAt', isGreaterThanOrEqualTo: Timestamp.fromDate(weekAgo))
          .snapshots(),
      builder: (context, snap) {
        final status = <String, String>{
          for (final d in snap.data?.docs ?? const [])
            d.id: (d.data()['status'] as String?) ?? ''
        };
        final todays =
            dosesBetween(meds, today, today.add(const Duration(days: 1)));
        if (meds.isEmpty) {
          return const Center(
              child: Padding(
            padding: EdgeInsets.all(24),
            child: Text('Add your parent\'s medicines in the Medicines tab.',
                textAlign: TextAlign.center),
          ));
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Today', style: Theme.of(context).textTheme.titleLarge),
            if (todays.isEmpty) const Text('No doses today.'),
            for (final d in todays) _DoseTile(dose: d, status: status[d.id], now: now),
            const SizedBox(height: 24),
            Text('Last 7 days', style: Theme.of(context).textTheme.titleLarge),
            // shortcut: history is rebuilt from the current medicine list, so a
            // deleted medicine drops out of past days; store a daily rollup if
            // that matters.
            for (var i = 0; i < 7; i++)
              _DayRow(
                day: today.subtract(Duration(days: i)),
                meds: meds,
                status: status,
                now: now,
              ),
          ],
        );
      },
    );
  }
}

class _DoseTile extends StatelessWidget {
  const _DoseTile({required this.dose, required this.status, required this.now});
  final Dose dose;
  final String? status;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color, String label) = switch (status) {
      'taken' => (Icons.check_circle, Colors.green, 'Taken'),
      _ when status == 'missed' || now.isAfter(dose.due.add(ringLimit)) =>
        (Icons.cancel, Colors.red, 'Missed'),
      _ when now.isAfter(dose.due) => (Icons.alarm, Colors.orange, 'Ringing'),
      _ => (Icons.schedule, Colors.grey, 'Upcoming'),
    };
    return ListTile(
      leading: Icon(icon, color: color),
      title: Text(dose.med.name),
      subtitle: Text(formatDateTime(dose.due)),
      trailing: Text(label, style: TextStyle(color: color)),
    );
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow(
      {required this.day,
      required this.meds,
      required this.status,
      required this.now});
  final DateTime day;
  final List<Medicine> meds;
  final Map<String, String> status;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final end = day.add(const Duration(days: 1));
    final due = dosesBetween(meds, day, end.isAfter(now) ? now : end);
    final s = summarize(due, status, now);
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final total = s.taken + s.missed;
    return ListTile(
      dense: true,
      title: Text('${names[day.weekday - 1]} ${day.day}/${day.month}'),
      trailing: Text(
        total == 0 ? '—' : '${s.taken} of $total taken',
        style: TextStyle(color: s.missed > 0 ? Colors.red : Colors.green),
      ),
    );
  }
}

class _MedicinesTab extends StatelessWidget {
  const _MedicinesTab({required this.pairId, required this.meds});
  final String pairId;
  final List<Medicine> meds;

  @override
  Widget build(BuildContext context) {
    if (meds.isEmpty) {
      return const Center(child: Text('No medicines yet. Tap "Add medicine".'));
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        for (final m in meds)
          ListTile(
            leading: _Photo(m.photo, size: 48),
            title: Text(m.name),
            subtitle: Text([
              m.times.map(formatTime).join(', '),
              if (m.note.isNotEmpty) m.note
            ].join(' · ')),
            trailing: const Icon(Icons.edit),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => MedicineEditScreen(pairId: pairId, med: m))),
          ),
      ],
    );
  }
}

class _Photo extends StatelessWidget {
  const _Photo(this.base64, {required this.size});
  final String? base64;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: base64 == null
            ? Icon(Icons.medication, size: size * 0.7)
            : ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(base64Decode(base64!), fit: BoxFit.cover),
              ),
      );
}

class MedicineEditScreen extends StatefulWidget {
  const MedicineEditScreen({super.key, required this.pairId, this.med});
  final String pairId;
  final Medicine? med;
  @override
  State<MedicineEditScreen> createState() => _MedicineEditScreenState();
}

class _MedicineEditScreenState extends State<MedicineEditScreen> {
  late final _name = TextEditingController(text: widget.med?.name);
  late final _note = TextEditingController(text: widget.med?.note);
  late final List<String> _times = [...?widget.med?.times]..sort();
  late String? _photo = widget.med?.photo;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto(ImageSource source) async {
    try {
      // Small enough to store inside the Firestore doc (1 MB limit), so no
      // paid Cloud Storage bucket is needed.
      final f = await ImagePicker().pickImage(
          source: source, maxWidth: 480, maxHeight: 480, imageQuality: 60);
      if (f == null) return;
      final bytes = await f.readAsBytes();
      if (bytes.length > 300 * 1024) {
        if (mounted) showError(context, 'Photo is too large, try another');
        return;
      }
      setState(() => _photo = base64Encode(bytes));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _addTime() async {
    final t = await showTimePicker(
        context: context, initialTime: const TimeOfDay(hour: 8, minute: 0));
    if (t == null) return;
    final s =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    if (!_times.contains(s)) setState(() => _times..add(s)..sort());
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || _times.isEmpty) {
      showError(context, 'Please enter a name and at least one time');
      return;
    }
    setState(() => _saving = true);
    final col = pairDoc(widget.pairId).collection('medicines');
    final old = widget.med;
    final timesChanged = old == null || old.times.toSet().length != _times.length ||
        !old.times.toSet().containsAll(_times);
    final data = {
      'name': name,
      'note': _note.text.trim(),
      'times': _times,
      'photo': _photo,
      // Only doses after a schedule change count, so a new 8 AM time added at
      // noon is not reported as missed today.
      if (timesChanged) 'activeFrom': Timestamp.now(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    try {
      await (old == null ? col.doc().set(data) : col.doc(old.id).update(data));
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showError(context, e);
      }
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${widget.med!.name}?'),
        content: const Text('Alarms for this medicine will stop.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await pairDoc(widget.pairId)
          .collection('medicines')
          .doc(widget.med!.id)
          .delete();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.med == null ? 'Add medicine' : 'Edit medicine'),
          actions: [
            if (widget.med != null)
              IconButton(
                  onPressed: _delete,
                  icon: const Icon(Icons.delete),
                  tooltip: 'Delete'),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _name,
              maxLength: 60,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                  labelText: 'Medicine name (shown and spoken)',
                  border: OutlineInputBorder()),
            ),
            TextField(
              controller: _note,
              maxLength: 80,
              decoration: const InputDecoration(
                  labelText: 'Note, e.g. "1 tablet after food"',
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            Row(children: [
              _Photo(_photo, size: 96),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OutlinedButton.icon(
                          onPressed: () => _pickPhoto(ImageSource.camera),
                          icon: const Icon(Icons.photo_camera),
                          label: const Text('Take photo of pill')),
                      OutlinedButton.icon(
                          onPressed: () => _pickPhoto(ImageSource.gallery),
                          icon: const Icon(Icons.photo),
                          label: const Text('Choose from gallery')),
                    ]),
              ),
            ]),
            const SizedBox(height: 24),
            Text('Times', style: Theme.of(context).textTheme.titleMedium),
            for (final t in _times)
              ListTile(
                title: Text(formatTime(t), style: const TextStyle(fontSize: 20)),
                trailing: IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Remove time',
                    onPressed: () => setState(() => _times.remove(t))),
              ),
            if (_times.length < 8)
              TextButton.icon(
                  onPressed: _addTime,
                  icon: const Icon(Icons.add_alarm),
                  label: const Text('Add a time')),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_saving ? 'Saving…' : 'Save'),
              ),
            ),
          ],
        ),
      );
}

class _ParentPhoneTab extends StatelessWidget {
  const _ParentPhoneTab({required this.pairId, required this.pair});
  final String pairId;
  final Map<String, dynamic>? pair;

  @override
  Widget build(BuildContext context) {
    final p = pair!;
    final connected = p['parentUid'] != null;
    final expires = (p['codeExpiresAt'] as Timestamp?)?.toDate();
    final codeValid = expires != null && DateTime.now().isBefore(expires);
    final lastSeen = (p['lastSeen'] as Timestamp?)?.toDate();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!connected) ...[
          const Text('Connect your parent\'s phone',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text(
              '1. Install Dawai Reminder on your parent\'s phone.\n'
              '2. Choose "My parent\'s phone".\n'
              '3. Enter this code:'),
          const SizedBox(height: 16),
          Center(
            child: SelectableText(
              codeValid ? p['code'] as String : '------',
              style: const TextStyle(
                  fontSize: 48, letterSpacing: 8, fontWeight: FontWeight.bold),
            ),
          ),
          Center(
              child: Text(codeValid
                  ? 'Valid until ${formatDateTime(expires)}, ${expires.day}/${expires.month}'
                  : 'Code expired')),
          TextButton(
            onPressed: () async {
              try {
                await _issueCode(pairId);
              } catch (e) {
                if (context.mounted) showError(context, e);
              }
            },
            child: const Text('Get a new code'),
          ),
        ] else ...[
          const ListTile(
            leading: Icon(Icons.check_circle, color: Colors.green, size: 36),
            title: Text('Parent\'s phone is connected'),
          ),
          ListTile(
            title: const Text('Reminder app last opened on their phone'),
            subtitle: Text(lastSeen == null
                ? 'Not yet'
                : '${formatDateTime(lastSeen)}, ${lastSeen.day}/${lastSeen.month}'),
          ),
        ],
        const Divider(height: 32),
        const Text('Spoken reminder language'),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'hi', label: Text('हिंदी')),
            ButtonSegment(value: 'en', label: Text('English')),
          ],
          selected: {(p['language'] as String?) ?? 'hi'},
          onSelectionChanged: (s) =>
              pairDoc(pairId).update({'language': s.first}).catchError(
                  (Object e) {
                if (context.mounted) showError(context, e);
              }),
        ),
        if (connected) ...[
          const Divider(height: 32),
          OutlinedButton(
            onPressed: () => _disconnect(context),
            child: const Text('Disconnect parent\'s phone (e.g. new phone)'),
          ),
        ],
        const SizedBox(height: 24),
        const Text(
          'Dawai Reminder only reminds of the schedule you enter. It does not give '
          'medical advice. Check doses with your doctor.',
          style: TextStyle(color: Colors.grey),
        ),
      ],
    );
  }

  Future<void> _disconnect(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Disconnect parent\'s phone?'),
        content: const Text(
            'Their phone stops getting alarms. You get a new code to connect again.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Disconnect')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await pairDoc(pairId).update({'parentUid': null});
      await _issueCode(pairId);
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}
