// The phone app's frame for a manager: bottom navigation, notification taps
// and Settings (sign out). The screens themselves are in manager_screens.dart,
// shared with the website; this file is phone-only (it uses lib/push).
import 'package:flutter/material.dart';

import '../data/repo.dart';
import '../push/push_service.dart';
import '../theme.dart';
import '../version.dart';
import 'manager_screens.dart';

/// Bottom navigation for a manager: Home, Reports, Settings (sign out and version only). No Deposits.
class ManagerShell extends StatefulWidget {
  const ManagerShell({super.key, required this.repo, required this.onSignedOut});
  final Repo repo;
  final VoidCallback onSignedOut;

  @override
  State<ManagerShell> createState() => _ManagerShellState();
}

class _ManagerShellState extends State<ManagerShell> with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.repo.registerPush();
    // A tapped notification (managers only get "not paid" and Day missed): open the alerts.
    PushService.onOpened(_openFromNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openFromNotification());
  }

  Future<void> _openFromNotification() async {
    final action = await PushService.takeOpenAction();
    if (action == null || !mounted) return;
    final nav = Navigator.of(context)..popUntil((r) => r.isFirst);
    setState(() => _tab = 0);
    if (action.open == 'home') return;
    await nav.push(MaterialPageRoute<void>(builder: (_) => ManagerAlertsScreen(repo: widget.repo.manager)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) widget.repo.load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: IndexedStack(
      index: _tab,
      children: [
        ManagerHomeScreen(repo: widget.repo.manager),
        ManagerReportsScreen(repo: widget.repo.manager, visible: _tab == 1),
        ManagerSettingsScreen(repo: widget.repo, onSignedOut: widget.onSignedOut),
      ],
    ),
    bottomNavigationBar: NavigationBar(
      selectedIndex: _tab,
      onDestinationSelected: (i) => setState(() => _tab = i),
      destinations: const [
        NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
        NavigationDestination(
          icon: Icon(Icons.bar_chart_outlined),
          selectedIcon: Icon(Icons.bar_chart),
          label: 'Reports',
        ),
        NavigationDestination(icon: Icon(Icons.tune_outlined), selectedIcon: Icon(Icons.tune), label: 'Settings'),
      ],
    ),
  );
}

class ManagerSettingsScreen extends StatelessWidget {
  const ManagerSettingsScreen({super.key, required this.repo, required this.onSignedOut});
  final Repo repo;
  final VoidCallback onSignedOut;

  Future<void> _signOut(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out this phone?'),
        content: const Text('To use the app again, you join with the team code and an owner approves it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok != true) return;
    await repo.leaveThisPhone();
    onSignedOut();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            title: Text(repo.me?.name ?? ''),
            subtitle: const Text('Manager'),
            trailing: TextButton(onPressed: () => _signOut(context), child: const Text('Sign out')),
          ),
        ),
        const SizedBox(height: 16),
        Center(
          child: Text(appVersionLabel, style: const TextStyle(color: Palette.ink2)),
        ),
      ],
    ),
  );
}
