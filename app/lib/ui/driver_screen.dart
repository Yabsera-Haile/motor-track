// A driver's page (every bike he drove, a section each, and his total) and
// the list of drivers, current and former (0.11.0). Owners and members only:
// managers have their own screens, without amounts.
import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/phone.dart';
import '../data/repo.dart';
import '../format.dart';
import '../theme.dart';
import 'driver_sheets.dart';
import 'record_payment_sheet.dart';

/// "Current", "Starts 7 Dec", "Ended"
String assignmentStateLabel(Assignment a) => switch (a.state) {
  AssignmentState.current => a.isActive ? 'Now' : 'Now · switched off',
  AssignmentState.upcoming => 'Starts ${shortDate(a.startDate)}',
  AssignmentState.ended => 'Ended',
};

/// "Owes 6,000 RWF · 1 day", "3,000 RWF overpaid", "Nothing owed"
String assignmentMoneyLine(Assignment a) => [
  if (a.owed > 0) 'Owes ${rwf(a.owed)} RWF · ${daysWord(a.daysOwed)}',
  if (a.credit > 0) '${rwf(a.credit)} RWF ${a.ended ? 'overpaid' : 'credit'}',
  if (a.owed == 0 && a.credit == 0) 'Nothing owed',
].join(' · ');

/// Who drove a bike when: each driver, his dates and what he owes; the bike's total.
class DriversTimelineCard extends StatelessWidget {
  const DriversTimelineCard({super.key, required this.assignments, required this.onOpen});
  final List<Assignment> assignments;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final total = AssignmentTotals(assignments);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Drivers', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            for (final a in assignments.reversed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(a.driverName, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('${a.dates} · ${assignmentMoneyLine(a)}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(assignmentStateLabel(a), style: const TextStyle(fontSize: 12, color: Palette.ink2)),
                    const Icon(Icons.chevron_right, color: Palette.ink2),
                  ],
                ),
                onTap: () => onOpen(a.driverId),
              ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 2),
              child: Text(
                'This bike: ${rwf(total.collected)} RWF collected'
                '${total.owed > 0 ? ' · ${rwf(total.owed)} RWF owed' : ''}'
                '${total.writtenOff > 0 ? ' · ${rwf(total.writtenOff)} RWF written off' : ''}',
                style: const TextStyle(fontSize: 13, color: Palette.ink2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DriverScreen extends StatefulWidget {
  const DriverScreen({super.key, required this.repo, required this.driverId});
  final Repo repo;
  final String driverId;

  @override
  State<DriverScreen> createState() => _DriverScreenState();
}

class _DriverScreenState extends State<DriverScreen> {
  late Future<List<PaymentRow>> _payments;
  final Map<String, Future<List<WriteOff>>> _writeOffs = {};

  Repo get repo => widget.repo;

  @override
  void initState() {
    super.initState();
    _payments = repo.driverPayments(widget.driverId);
    repo.addListener(_reload);
  }

  @override
  void dispose() {
    repo.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _payments = repo.driverPayments(widget.driverId);
      _writeOffs.clear();
    });
  }

  Future<List<WriteOff>> _writeOffsOf(String assignmentId) => _writeOffs[assignmentId] ??= repo.writeOffs(assignmentId);

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _undo(WriteOff w) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Undo this write-off of ${rwf(w.amount)} RWF?'),
        content: Text('${daysWord(w.days.length)} owe again. The log keeps a record.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Undo')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final status = await repo.undoWriteOff(w.id);
      _snack(switch (status) {
        'ok' => 'The days owe again.',
        'not_owner' => 'Only an owner can undo a write-off.',
        _ => 'It was already undone.',
      });
    } catch (_) {
      _snack("Couldn't save. Check your connection and try again.");
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: repo,
    builder: (context, _) {
      final d = repo.driver(widget.driverId);
      if (d == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('Driver not found.')),
        );
      }
      final list = repo.assignmentsOfDriver(d.id);
      final total = AssignmentTotals(list);
      return Scaffold(
        appBar: AppBar(
          title: const Text('Driver'),
          actions: [
            if (repo.isOwner)
              IconButton(
                tooltip: 'Edit driver',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => showEditDriverSheet(context, repo, d),
              ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: repo.load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              Text(d.name, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                [
                  d.phone.trim().isEmpty ? 'No phone number' : displayPhone(d.phone),
                  d.isFormer ? 'former driver' : 'drives ${d.currentPlate}',
                ].join(' · '),
                style: const TextStyle(fontSize: 14, color: Palette.ink2),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final u in d.momoUsernames)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(color: Palette.muteBg, borderRadius: BorderRadius.circular(8)),
                      child: Text(u, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SectionLabel(total.owed > 0 ? 'Owes, on every bike' : 'Owes'),
                      const SizedBox(height: 6),
                      Text(
                        '${rwf(total.owed)} RWF',
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                          color: total.owed > 0 ? Palette.bad : Palette.ok,
                          fontFeatures: tabular,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (total.owed > 0) daysWord(total.daysOwed),
                          '${rwf(total.collected)} RWF collected',
                          if (total.credit > 0) '${rwf(total.credit)} RWF overpaid or credit',
                          if (total.writtenOff > 0) '${rwf(total.writtenOff)} RWF written off',
                        ].join(' · '),
                        style: const TextStyle(fontSize: 14, color: Palette.ink2, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ),
              for (final a in list.reversed) ...[
                const SizedBox(height: 12),
                _AssignmentCard(
                  assignment: a,
                  isOwner: repo.isOwner,
                  writeOffs: _writeOffsOf(a.id),
                  memberName: repo.memberName,
                  onRecord: () {
                    final v = repo.vehicles.where((x) => x.id == a.vehicleId).firstOrNull;
                    if (v != null) showRecordPayment(context, repo, v, assignment: a.ended ? a : null);
                  },
                  onWriteOff: () async {
                    if (await showWriteOffSheet(context, repo, a)) _snack('Written off.');
                  },
                  onUndo: _undo,
                ),
              ],
              const SizedBox(height: 12),
              FutureBuilder<List<PaymentRow>>(
                future: _payments,
                builder: (context, snap) {
                  final ps = snap.data;
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('Payments', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                          if (snap.hasError)
                            const Padding(padding: EdgeInsets.all(12), child: Text("Couldn't load the payments."))
                          else if (ps == null)
                            const Padding(
                              padding: EdgeInsets.all(16),
                              child: Center(child: CircularProgressIndicator()),
                            )
                          else if (ps.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: Text('No payments yet.', style: TextStyle(color: Palette.ink2)),
                            ),
                          for (final p in ps ?? const <PaymentRow>[])
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '${shortDate(toKigali(p.paidAt))} · ${kigaliTime(p.paidAt)} · '
                                '${repo.assignments.where((a) => a.id == p.assignmentId).firstOrNull?.plate ?? ''}',
                              ),
                              subtitle: Text(p.coverText),
                              trailing: Text(
                                rwf(p.amount),
                                style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: tabular),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _AssignmentCard extends StatelessWidget {
  const _AssignmentCard({
    required this.assignment,
    required this.isOwner,
    required this.writeOffs,
    required this.memberName,
    required this.onRecord,
    required this.onWriteOff,
    required this.onUndo,
  });
  final Assignment assignment;
  final bool isOwner;
  final Future<List<WriteOff>> writeOffs;
  final String Function(String?) memberName;
  final VoidCallback onRecord;
  final VoidCallback onWriteOff;
  final ValueChanged<WriteOff> onUndo;

  @override
  Widget build(BuildContext context) {
    final a = assignment;
    final per = switch (a.frequency) {
      Frequency.daily => 'day',
      Frequency.weekly => 'week',
      Frequency.monthly => 'month',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                PlateChip(a.plate, small: true),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(a.dates, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                Text(assignmentStateLabel(a), style: const TextStyle(fontSize: 12, color: Palette.ink2)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              assignmentMoneyLine(a),
              style: TextStyle(fontWeight: FontWeight.w600, color: a.owed > 0 ? Palette.bad : Palette.ink),
            ),
            const SizedBox(height: 2),
            Text(
              [
                '${rwf(a.amount)} RWF / $per',
                '${rwf(a.collected)} of ${rwf(a.expected)} RWF',
                if (a.missed > 0) '${a.missed} missed',
                if (a.excusedDays > 0) '${a.excusedDays} excused',
                if (a.writtenOffDays > 0) '${daysWord(a.writtenOffDays)} written off',
              ].join(' · '),
              style: const TextStyle(fontSize: 13, color: Palette.ink2),
            ),
            if (a.ended) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: onRecord,
                    icon: const Icon(Icons.payments_outlined, size: 18),
                    label: const Text('Record payment'),
                  ),
                  if (isOwner && a.owed > 0)
                    OutlinedButton.icon(
                      onPressed: onWriteOff,
                      icon: const Icon(Icons.money_off_outlined, size: 18),
                      label: const Text('Write off…'),
                    ),
                ],
              ),
            ],
            FutureBuilder<List<WriteOff>>(
              future: writeOffs,
              builder: (context, snap) {
                final ws = snap.data ?? const <WriteOff>[];
                if (ws.isEmpty) return const SizedBox.shrink();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Divider(height: 20),
                    for (final w in ws)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          '${w.undone ? 'Undone: ' : ''}Wrote off ${daysWord(w.days.length)} · ${rwf(w.amount)} RWF',
                          style: TextStyle(
                            decoration: w.undone ? TextDecoration.lineThrough : null,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${w.days.map((d) => shortDate(d.$1)).join(', ')} · "${w.reason}" · '
                          '${memberName(w.createdBy)}, ${shortDate(toKigali(w.createdAt))}',
                        ),
                        trailing: isOwner && !w.undone
                            ? TextButton(onPressed: () => onUndo(w), child: const Text('Undo'))
                            : null,
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Every driver: those with a bike first, then former drivers, those who owe first.
class DriversScreen extends StatelessWidget {
  const DriversScreen({super.key, required this.repo});
  final Repo repo;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: repo,
    builder: (context, _) {
      final current = [
        for (final d in repo.drivers)
          if (!d.isFormer) d,
      ];
      final former = [
        for (final d in repo.drivers)
          if (d.isFormer) d,
      ]..sort((a, b) => b.owed != a.owed ? b.owed.compareTo(a.owed) : a.name.compareTo(b.name));
      void open(Driver d) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DriverScreen(repo: repo, driverId: d.id),
        ),
      );
      return Scaffold(
        appBar: AppBar(title: const Text('Drivers')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            const SectionLabel('With a bike'),
            if (current.isEmpty)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('None.', style: TextStyle(color: Palette.ink2)),
              ),
            for (final d in current)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(driverLine(d, amounts: true)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(d),
              ),
            const SizedBox(height: 16),
            const SectionLabel('Former drivers'),
            if (former.isEmpty)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('None.', style: TextStyle(color: Palette.ink2)),
              ),
            for (final d in former)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(driverLine(d, amounts: true)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(d),
              ),
          ],
        ),
      );
    },
  );
}
