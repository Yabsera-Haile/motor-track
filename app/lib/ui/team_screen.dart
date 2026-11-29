import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/repo.dart';
import '../data/team.dart';
import '../format.dart';
import '../theme.dart';

/// Settings → Team (owners): approve new phones, change roles, remove people,
/// sign phones out, website accounts, and the log of all of it.
class TeamScreen extends StatefulWidget {
  const TeamScreen({super.key, required this.repo});
  final Repo repo;

  @override
  State<TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends State<TeamScreen> {
  late Future<(List<TeamRequest>, List<TeamPhone>, List<WebAccount>, List<TeamLogEntry>)> _data = _load();

  Future<(List<TeamRequest>, List<TeamPhone>, List<WebAccount>, List<TeamLogEntry>)> _load() async => (
    await widget.repo.teamRequests(),
    await widget.repo.teamPhones(),
    await widget.repo.webAccounts(),
    await widget.repo.teamLog(),
  );

  void _reload() => setState(() => _data = _load());

  Future<void> _do(Future<String> Function() action, {String Function(String) say = teamResultText}) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final status = await action();
      messenger.showSnackBar(SnackBar(content: Text(say(status))));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(say('error'))));
    }
    _reload();
  }

  Future<void> _allowReader(TeamPhone p) async {
    final name = widget.repo.memberName(p.memberId);
    if (await _confirm(
      "Allow $name's phone to read MoMo payments?",
      "$name is a manager. Managers never see amounts in the app, but this phone receives the team's "
          'MoMo money and would upload every payment. Only allow it if that is meant to be. '
          'Payments waiting on the phone go up next.',
      'Allow',
    )) {
      await _do(() => widget.repo.allowReader(p.id));
    }
  }

  Future<void> _approveJoin(TeamRequest r) async {
    if (await _confirm(
      'Let ${r.newName} join the team?',
      'They join as a manager: they see the bikes and the days, never an amount. '
          'Only approve it if you know who it is.',
      'Approve',
    )) {
      await _do(() => widget.repo.decideRequest(r.id, approve: true));
    }
  }

  Future<void> _addWebAccount(List<WebAccount> accounts) async {
    final withAccount = {for (final a in accounts.where((a) => !a.disabled)) a.memberId};
    final managers = [
      for (final m in widget.repo.members)
        if (!m.removed && m.role == 'manager' && !withAccount.contains(m.id)) m,
    ];
    final status = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AddWebAccountSheet(repo: widget.repo, managers: managers),
    );
    if (status == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(webAccountResultText(status))));
    _reload();
  }

  Future<bool> _confirm(String title, String text, String ok) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: Text(ok)),
          ],
        ),
      ) ??
      false;

  Future<void> _approveLink(TeamRequest r) async {
    var signOutOld = false;
    final name = widget.repo.memberName(r.memberId);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: Text('Let this phone sign in as $name?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Only approve it if you know it is really them, on a new phone.'),
              CheckboxListTile(
                value: signOutOld,
                onChanged: (v) => setLocal(() => signOutOld = v ?? false),
                contentPadding: EdgeInsets.zero,
                title: Text('Also sign out $name\'s other phones'),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Approve')),
          ],
        ),
      ),
    );
    if (ok == true) await _do(() => widget.repo.decideRequest(r.id, approve: true, signOutOld: signOutOld));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.repo,
    builder: (context, _) {
      final repo = widget.repo;
      final me = repo.me?.id;
      final people = repo.members;
      return Scaffold(
        appBar: AppBar(title: const Text('Team')),
        body: RefreshIndicator(
          onRefresh: () async {
            _reload();
            await _data;
          },
          child: FutureBuilder(
            future: _data,
            builder: (context, snap) {
              if (snap.hasError) {
                return ListView(
                  children: const [Padding(padding: EdgeInsets.all(24), child: Text("Couldn't load the team."))],
                );
              }
              final data = snap.data;
              if (data == null) return const Center(child: CircularProgressIndicator());
              final (requests, phones, webAccounts, log) = data;
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  if (requests.isNotEmpty) ...[
                    const _Heading('Waiting for approval'),
                    for (final r in requests)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 12, 8, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                requestText(r, repo.memberName),
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'Asked ${shortDate(toKigali(r.createdAt))} ${kigaliTime(r.createdAt)} · '
                                'expires ${kigaliTime(r.expiresAt)} ${shortDate(toKigali(r.expiresAt))}',
                                style: const TextStyle(fontSize: 12, color: Palette.ink2),
                              ),
                              if (cannotDecide(r, me) case final why?)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  child: Text(why, style: const TextStyle(fontSize: 13, color: Palette.warn)),
                                )
                              else
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    TextButton(
                                      onPressed: () => _do(() => repo.decideRequest(r.id, approve: false)),
                                      child: const Text('Reject'),
                                    ),
                                    FilledButton(
                                      onPressed: () => switch (r.kind) {
                                        'link' => _approveLink(r),
                                        'join' => _approveJoin(r),
                                        _ => _do(() => repo.decideRequest(r.id, approve: true)),
                                      },
                                      child: const Text('Approve'),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                  const _Heading('People'),
                  Card(
                    child: Column(
                      children: [
                        for (final m in people.where((m) => !m.removed))
                          ListTile(
                            title: Text(m.id == me ? '${m.name} (you)' : m.name),
                            subtitle: Text(roleLabel(m.role)),
                            trailing: PopupMenuButton<String>(
                              tooltip: 'Change ${m.name}',
                              onSelected: (a) async {
                                if (a == 'remove') {
                                  if (await _confirm(
                                    'Remove ${m.name}?',
                                    'All their phones are signed out and the name leaves the team. '
                                        'What they recorded stays in the history.${m.isOwner ? ' Another owner has to approve it.' : ''}',
                                    'Remove',
                                  )) {
                                    await _do(() => repo.removeMember(m.id));
                                  }
                                } else {
                                  await _do(() => repo.setMemberRole(m.id, a));
                                }
                              },
                              itemBuilder: (_) => [
                                for (final role in const ['owner', 'member', 'manager'])
                                  if (role != m.role)
                                    PopupMenuItem(value: role, child: Text('Make ${roleLabel(role).toLowerCase()}')),
                                const PopupMenuItem(
                                  value: 'remove',
                                  child: Text('Remove', style: TextStyle(color: Palette.bad)),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  const _Heading('Phones'),
                  Card(
                    child: Column(
                      children: [
                        for (final p in phones) ...[
                          ListTile(
                            title: Text(
                              '${repo.memberName(p.memberId)}${p.thisPhone ? ' · this phone' : ''}${p.isReader ? ' · Reader' : ''}',
                            ),
                            subtitle: Text(
                              [
                                p.lastSeen == null
                                    ? 'Joined ${shortDate(toKigali(p.createdAt))}'
                                    : 'Last seen ${shortDate(toKigali(p.lastSeen!))} ${kigaliTime(p.lastSeen!)}',
                                if (p.isReader && p.readerPaused) 'Reader paused: payments wait on the phone',
                                if (p.isReader && p.readerAllowed && !p.readerPaused) 'Reader allowed by an owner',
                              ].join('\n'),
                              style: p.isReader && p.readerPaused ? const TextStyle(color: Palette.warn) : null,
                            ),
                            trailing: TextButton(
                              onPressed: () async {
                                if (await _confirm(
                                  'Sign out this phone?',
                                  'It loses access at once.${p.isReader ? ' It stops reading MoMo SMS too.' : ''}'
                                      '${p.thisPhone ? ' This is the phone you are using.' : ''}',
                                  'Sign out',
                                )) {
                                  await _do(() => repo.signOutDevice(p.id));
                                }
                              },
                              child: const Text('Sign out'),
                            ),
                          ),
                          if (p.isReader && p.readerPaused)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: FilledButton.tonal(
                                  onPressed: () => _allowReader(p),
                                  child: const Text("Allow this phone's Reader"),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  const _Heading('Website accounts'),
                  Card(
                    child: Column(
                      children: [
                        for (final a in webAccounts)
                          ListTile(
                            title: Text(a.email),
                            subtitle: Text(
                              '${a.name} · ${roleLabel(a.role)}${a.memberRemoved ? ' (removed)' : ''}\n${webAccountStatus(a)}',
                            ),
                            isThreeLine: true,
                            trailing: a.disabled
                                ? TextButton(
                                    onPressed: () async {
                                      if (await _confirm(
                                        'Turn ${a.email} back on?',
                                        '${a.name} can sign in to the website with Google again. '
                                            'To give this address to someone else, use Add a website account.',
                                        'Turn back on',
                                      )) {
                                        await _do(() => repo.enableWebAccount(a.userId), say: webAccountResultText);
                                      }
                                    },
                                    child: const Text('Turn back on'),
                                  )
                                : PopupMenuButton<String>(
                                    tooltip: 'Change ${a.email}',
                                    onSelected: (action) async {
                                      if (action == 'sign_out') {
                                        if (await _confirm(
                                          'Sign ${a.name} out of the website?',
                                          'They lose access at once, on every computer. They can sign in again with Google.',
                                          'Sign out',
                                        )) {
                                          await _do(() => repo.signOutWebAccount(a.userId), say: webAccountResultText);
                                        }
                                      } else if (await _confirm(
                                        'Switch off ${a.email}?',
                                        'They lose access at once and can\'t sign in to the website again with this address. '
                                            '${a.name} stays on the team; to take them off, use Remove above.',
                                        'Switch off',
                                      )) {
                                        await _do(() => repo.disableWebAccount(a.userId), say: webAccountResultText);
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(value: 'sign_out', child: Text('Sign out now')),
                                      PopupMenuItem(
                                        value: 'disable',
                                        child: Text('Switch off', style: TextStyle(color: Palette.bad)),
                                      ),
                                    ],
                                  ),
                          ),
                        ListTile(
                          leading: const Icon(Icons.add),
                          title: const Text('Add a website account'),
                          subtitle: const Text('A manager signs in on the website with Google'),
                          onTap: () => _addWebAccount(webAccounts),
                        ),
                      ],
                    ),
                  ),
                  if (log.isNotEmpty) ...[
                    const _Heading('Log'),
                    for (final e in log.take(40))
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(
                          teamLogText(e, repo.memberName),
                          style: const TextStyle(fontSize: 13, color: Palette.ink2),
                        ),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
    child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
  );
}

/// Settings tile that opens [TeamScreen] (owners only).
class TeamTile extends StatelessWidget {
  const TeamTile({super.key, required this.repo});
  final Repo repo;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const Icon(Icons.group_outlined),
      title: const Text('Manage team'),
      subtitle: const Text('Approve phones, roles, remove people, sign out phones, website accounts'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TeamScreen(repo: repo))),
    ),
  );
}

/// Add a website account: a Gmail address, for a manager on the team or someone new.
class _AddWebAccountSheet extends StatefulWidget {
  const _AddWebAccountSheet({required this.repo, required this.managers});
  final Repo repo;
  final List<Member> managers;

  @override
  State<_AddWebAccountSheet> createState() => _AddWebAccountSheetState();
}

class _AddWebAccountSheetState extends State<_AddWebAccountSheet> {
  final _email = TextEditingController();
  final _name = TextEditingController();

  /// Null: someone new.
  String? _memberId;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _ready => !_busy && _email.text.trim().contains('@') && (_memberId != null || _name.text.trim().isNotEmpty);

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final status = await widget.repo.createWebAccount(
      email: _email.text.trim(),
      memberId: _memberId,
      name: _memberId == null ? _name.text.trim() : null,
    );
    if (!mounted) return;
    if (status == 'ok') return Navigator.pop(context, status);
    setState(() {
      _busy = false;
      _error = webAccountResultText(status);
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Add a website account', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        const Text(
          'They sign in on the website with Google, using this address. Website accounts are for '
          'managers: they see the bikes and the days, never an amount. After 7 days without use '
          'they have to sign in again.',
          style: TextStyle(fontSize: 14, color: Palette.ink2, height: 1.4),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Gmail address'),
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<String?>(
          initialValue: _memberId,
          decoration: const InputDecoration(labelText: 'Who is it?'),
          items: [
            const DropdownMenuItem(value: null, child: Text('Someone new')),
            for (final m in widget.managers) DropdownMenuItem(value: m.id, child: Text(m.name)),
          ],
          onChanged: (v) => setState(() => _memberId = v),
        ),
        if (_memberId == null) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Their name', helperText: 'They join the team as a manager.'),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            style: const TextStyle(color: Palette.bad, fontWeight: FontWeight.w500),
          ),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _ready ? _create : null,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
          child: _busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Create account'),
        ),
      ],
    ),
  );
}
