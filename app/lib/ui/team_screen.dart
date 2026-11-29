import 'package:flutter/material.dart';

import '../data/repo.dart';
import '../data/team.dart';
import '../format.dart';
import '../theme.dart';

/// Settings → Team (owners): approve new phones, change roles, remove people,
/// sign phones out, and the log of all of it.
class TeamScreen extends StatefulWidget {
  const TeamScreen({super.key, required this.repo});
  final Repo repo;

  @override
  State<TeamScreen> createState() => _TeamScreenState();
}

class _TeamScreenState extends State<TeamScreen> {
  late Future<(List<TeamRequest>, List<TeamPhone>, List<TeamLogEntry>)> _data = _load();

  Future<(List<TeamRequest>, List<TeamPhone>, List<TeamLogEntry>)> _load() async =>
      (await widget.repo.teamRequests(), await widget.repo.teamPhones(), await widget.repo.teamLog());

  void _reload() => setState(() => _data = _load());

  Future<void> _do(Future<String> Function() action) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final status = await action();
      messenger.showSnackBar(SnackBar(content: Text(teamResultText(status))));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(teamResultText('error'))));
    }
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
              final (requests, phones, log) = data;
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
                                      onPressed: () => r.kind == 'link'
                                          ? _approveLink(r)
                                          : _do(() => repo.decideRequest(r.id, approve: true)),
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
                        for (final p in phones)
                          ListTile(
                            title: Text(
                              '${repo.memberName(p.memberId)}${p.thisPhone ? ' · this phone' : ''}${p.isReader ? ' · Reader' : ''}',
                            ),
                            subtitle: Text(
                              p.lastSeen == null
                                  ? 'Joined ${shortDate(toKigali(p.createdAt))}'
                                  : 'Last seen ${shortDate(toKigali(p.lastSeen!))} ${kigaliTime(p.lastSeen!)}',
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
      subtitle: const Text('Approve phones, roles, remove people, sign out phones'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => TeamScreen(repo: repo))),
    ),
  );
}
