// The website for managers: the same screens as a manager's phone (Home, a
// driver's page with the calendar, Reports, Alerts), laid out for a phone
// browser or a computer, behind Google sign-in.
//
// Never imports lib/reader, lib/push or data/repo.dart (test/web_imports_test.dart).
import 'dart:async';

import 'package:flutter/material.dart';

import '../data/manager_repo.dart';
import '../theme.dart';
import '../ui/manager_screens.dart';
import '../version.dart';
import 'web_auth.dart';

/// The bundled Roboto (pubspec.yaml): no font comes from anywhere else.
const webFontFamily = 'MotorTrackRoboto';

/// Wider than this: a side rail instead of the bottom bar.
const wideLayout = 800.0;

class WebApp extends StatelessWidget {
  const WebApp({super.key, required this.auth, required this.api});
  final WebAuth auth;
  final ManagerApi api;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Motor Track',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(fontFamily: webFontFamily),
    // On a big screen the app sits in the middle at a readable width.
    builder: (context, child) => ColoredBox(
      color: Palette.ground,
      child: Center(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 1100), child: child),
      ),
    ),
    home: WebGate(auth: auth, api: api),
  );
}

/// Sign in, "Ask an owner", or the manager's app, and back again whenever the
/// session ends (Sign out now, 7 days without use, switched off).
class WebGate extends StatefulWidget {
  const WebGate({super.key, required this.auth, required this.api});
  final WebAuth auth;
  final ManagerApi api;

  @override
  State<WebGate> createState() => _WebGateState();
}

class _WebGateState extends State<WebGate> {
  WebAccess? _access;
  ManagerRepo? _repo;
  bool _offline = false;
  bool _checking = false;
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.auth.changes.listen((_) => _check());
    if (widget.auth.refusal != null) {
      // Supabase Auth turned this Google account away (not invited, or switched off).
      _access = const NoAccess();
    } else {
      _check();
    }
  }

  @override
  void dispose() {
    _changes?.cancel();
    _closeRepo();
    super.dispose();
  }

  void _closeRepo() {
    _repo?.removeListener(_onRepo);
    _repo?.dispose();
    _repo = null;
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      final access = await widget.auth.check();
      if (!mounted) return;
      if (access is Allowed) {
        _repo ??= ManagerRepo(widget.api)..addListener(_onRepo);
        _repo!.me = access.me;
        setState(() {
          _access = access;
          _offline = false;
        });
        await _repo!.load();
      } else {
        _closeRepo();
        setState(() {
          _access = access;
          _offline = false;
        });
      }
    } catch (e) {
      debugPrint('web gate: $e');
      if (mounted && _access == null) setState(() => _offline = true);
    } finally {
      _checking = false;
    }
  }

  /// The database stopped answering this account: find out why (ended, or switched off).
  void _onRepo() {
    if (_repo?.accessLost ?? false) _check();
  }

  Future<void> _signOut() async {
    _closeRepo();
    setState(() => _access = const SignedOut());
    await widget.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final access = _access;
    if (_offline) return _Offline(onRetry: _check);
    return switch (access) {
      null => const Scaffold(body: Center(child: CircularProgressIndicator())),
      SignedOut() => SignInScreen(onSignIn: widget.auth.signIn),
      NoAccess(:final email) => NoAccessScreen(email: email, onOtherAccount: _signOut),
      Allowed(:final email) when _repo != null => WebShell(repo: _repo!, email: email, onSignOut: _signOut),
      Allowed() => const Scaffold(body: Center(child: CircularProgressIndicator())),
    };
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(color: Palette.ink, borderRadius: BorderRadius.circular(14)),
        child: const Icon(Icons.two_wheeler, color: Colors.white, size: 28),
      ),
      const SizedBox(width: 12),
      const Text('Motor Track', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
    ],
  );
}

/// A centred card for the screens before the app (sign in, no access, offline).
class _Panel extends StatelessWidget {
  const _Panel({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(alignment: Alignment.centerLeft, child: _Brand()),
              const SizedBox(height: 32),
              ...children,
            ],
          ),
        ),
      ),
    ),
  );
}

class SignInScreen extends StatelessWidget {
  const SignInScreen({super.key, required this.onSignIn});
  final Future<void> Function() onSignIn;

  @override
  Widget build(BuildContext context) => _Panel(
    children: [
      const Text('Sign in', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      const Text(
        'For managers. Use the Google account an owner added for you in the app.',
        style: TextStyle(fontSize: 15, color: Palette.ink2, height: 1.45),
      ),
      const SizedBox(height: 28),
      FilledButton.icon(
        onPressed: onSignIn,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: const Icon(Icons.login),
        label: const Text('Sign in with Google'),
      ),
      const SizedBox(height: 14),
      const Text(
        'You are signed out after 7 days without use.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: Palette.ink2),
      ),
    ],
  );
}

class NoAccessScreen extends StatelessWidget {
  const NoAccessScreen({super.key, this.email, required this.onOtherAccount});
  final String? email;
  final Future<void> Function() onOtherAccount;

  @override
  Widget build(BuildContext context) => _Panel(
    children: [
      const Icon(Icons.lock_outline, size: 40, color: Palette.ink2),
      const SizedBox(height: 12),
      const Text('Ask an owner for access', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      Text(
        '${email ?? 'This Google account'} can\'t open Motor Track. The website is for managers an owner '
        'has added: in the app, Settings → Manage team → Website accounts. If yours was switched off, '
        'an owner can turn it back on.',
        style: const TextStyle(fontSize: 15, color: Palette.ink2, height: 1.45),
      ),
      const SizedBox(height: 24),
      OutlinedButton(onPressed: onOtherAccount, child: const Text('Use another Google account')),
    ],
  );
}

class _Offline extends StatelessWidget {
  const _Offline({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => _Panel(
    children: [
      const Icon(Icons.wifi_off, size: 40, color: Palette.ink2),
      const SizedBox(height: 12),
      const Text("Can't reach the server", style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      const Text('Check your internet connection.', style: TextStyle(color: Palette.ink2)),
      const SizedBox(height: 20),
      FilledButton(onPressed: onRetry, child: const Text('Try again')),
    ],
  );
}

/// Home, Reports and Account: a bottom bar on a phone, a side rail on a computer.
class WebShell extends StatefulWidget {
  const WebShell({super.key, required this.repo, required this.onSignOut, this.email});
  final ManagerRepo repo;
  final String? email;
  final Future<void> Function() onSignOut;

  @override
  State<WebShell> createState() => _WebShellState();
}

class _WebShellState extends State<WebShell> {
  int _tab = 0;

  static const _destinations = [
    (Icons.home_outlined, Icons.home, 'Home'),
    (Icons.bar_chart_outlined, Icons.bar_chart, 'Reports'),
    (Icons.person_outline, Icons.person, 'Account'),
  ];

  @override
  Widget build(BuildContext context) {
    final body = IndexedStack(
      index: _tab,
      children: [
        ManagerHomeScreen(repo: widget.repo),
        ManagerReportsScreen(repo: widget.repo, visible: _tab == 1),
        WebAccountScreen(repo: widget.repo, email: widget.email, onSignOut: widget.onSignOut),
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= wideLayout) {
          return Scaffold(
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: _tab,
                  onDestinationSelected: (i) => setState(() => _tab = i),
                  labelType: NavigationRailLabelType.all,
                  backgroundColor: Palette.ground,
                  leading: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Icon(Icons.two_wheeler, size: 28),
                  ),
                  destinations: [
                    for (final (icon, selected, label) in _destinations)
                      NavigationRailDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: Text(label)),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            ),
          );
        }
        return Scaffold(
          body: body,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              for (final (icon, selected, label) in _destinations)
                NavigationDestination(icon: Icon(icon), selectedIcon: Icon(selected), label: label),
            ],
          ),
        );
      },
    );
  }
}

/// Who is signed in, and Sign out.
class WebAccountScreen extends StatelessWidget {
  const WebAccountScreen({super.key, required this.repo, required this.onSignOut, this.email});
  final ManagerRepo repo;
  final String? email;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Account')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(repo.me?.name ?? '', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text([if (email != null) email!, 'Manager'].join(' · '), style: const TextStyle(color: Palette.ink2)),
                const SizedBox(height: 16),
                FilledButton.icon(onPressed: onSignOut, icon: const Icon(Icons.logout), label: const Text('Sign out')),
                const SizedBox(height: 10),
                const Text(
                  'This browser is signed out after 7 days without use. An owner can also sign you out.',
                  style: TextStyle(fontSize: 13, color: Palette.ink2),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: Text('$appVersionLabel · website', style: const TextStyle(color: Palette.ink2)),
        ),
      ],
    ),
  );
}
