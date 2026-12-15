import 'package:alarm/alarm.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'child.dart';
import 'parent.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  await Alarm.init();
  runApp(const App());
}

final db = FirebaseFirestore.instance;
DocumentReference<Map<String, dynamic>> userDoc(String uid) =>
    db.collection('users').doc(uid);
DocumentReference<Map<String, dynamic>> pairDoc(String pairId) =>
    db.collection('pairs').doc(pairId);

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Dawai Reminder',
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF1B7F5B),
          useMaterial3: true,
        ),
        home: const Root(),
      );
}

/// Signs in (anonymously) and routes by the role saved on users/{uid}.
class Root extends StatefulWidget {
  const Root({super.key});
  @override
  State<Root> createState() => _RootState();
}

class _RootState extends State<Root> {
  late Future<User> _user = _signIn();

  Future<User> _signIn() async {
    final auth = FirebaseAuth.instance;
    return auth.currentUser ?? (await auth.signInAnonymously()).user!;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<User>(
        future: _user,
        builder: (context, snap) {
          if (snap.hasError) {
            return _Message(
              'Could not connect. Please check the internet and try again.',
              action: ('Try again', () => setState(() => _user = _signIn())),
            );
          }
          if (!snap.hasData) return const _Message('Loading…');
          final uid = snap.data!.uid;
          return StreamBuilder(
            stream: userDoc(uid).snapshots(),
            builder: (context, u) {
              if (u.hasError) return _Message('Error: ${u.error}');
              if (!u.hasData) return const _Message('Loading…');
              final data = u.data!.data();
              final role = data?['role'] as String?;
              final pairId = data?['pairId'] as String?;
              if (role == 'child' && pairId != null) {
                return ChildHome(uid: uid, pairId: pairId);
              }
              if (role == 'parent' && pairId != null) {
                return ParentHome(pairId: pairId);
              }
              return RoleScreen(uid: uid);
            },
          );
        },
      );
}

class RoleScreen extends StatelessWidget {
  const RoleScreen({super.key, required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 24),
                Text('Dawai Reminder',
                    style: Theme.of(context).textTheme.headlineLarge),
                const SizedBox(height: 8),
                const Text('Which phone is this?'),
                const Spacer(),
                _BigChoice(
                  icon: Icons.manage_accounts,
                  title: 'My phone',
                  subtitle: 'I will set up medicines for my parent',
                  onTap: () => createPairAsChild(context, uid),
                ),
                const SizedBox(height: 16),
                _BigChoice(
                  icon: Icons.elderly,
                  title: "My parent's phone",
                  subtitle: 'Alarms will ring on this phone',
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => ParentJoinScreen(uid: uid))),
                ),
                const Spacer(),
              ],
            ),
          ),
        ),
      );
}

class _BigChoice extends StatelessWidget {
  const _BigChoice(
      {required this.icon,
      required this.title,
      required this.subtitle,
      required this.onTap});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          contentPadding: const EdgeInsets.all(20),
          leading: Icon(icon, size: 40),
          title: Text(title, style: const TextStyle(fontSize: 22)),
          subtitle: Text(subtitle),
          onTap: onTap,
        ),
      );
}

class _Message extends StatelessWidget {
  const _Message(this.text, {this.action});
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(text, textAlign: TextAlign.center),
              if (action != null) ...[
                const SizedBox(height: 16),
                FilledButton(onPressed: action!.$2, child: Text(action!.$1)),
              ],
            ]),
          ),
        ),
      );
}

void showError(BuildContext context, Object e) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text('Something went wrong: $e')));
}
