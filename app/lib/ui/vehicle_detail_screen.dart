import 'package:flutter/material.dart';

import '../data/card_state.dart';
import '../data/excuses.dart';
import '../data/history.dart';
import '../data/models.dart';
import '../data/phone.dart';
import '../data/repo.dart';
import '../format.dart';
import '../theme.dart';
import 'call_driver.dart';
import 'driver_screen.dart';
import 'driver_sheets.dart';
import 'excuse_sheet.dart';
import 'home_screen.dart' show confirmDelete;
import 'message_driver_sheet.dart';
import 'record_payment_sheet.dart';
import 'vehicle_form_screen.dart';

class VehicleDetailScreen extends StatefulWidget {
  const VehicleDetailScreen({super.key, required this.repo, required this.vehicleId});
  final Repo repo;
  final String vehicleId;

  @override
  State<VehicleDetailScreen> createState() => _VehicleDetailScreenState();
}

class _VehicleDetailScreenState extends State<VehicleDetailScreen> {
  late Future<VehicleHistory> _history;
  late List<DateTime> _days;
  DateTime? _selected;

  Repo get repo => widget.repo;

  @override
  void initState() {
    super.initState();
    _history = _fetch();
    // Reload when anything changes, on this phone or another.
    repo.addListener(_reload);
  }

  @override
  void dispose() {
    repo.removeListener(_reload);
    super.dispose();
  }

  Future<VehicleHistory> _fetch() {
    _days = calendarDays(kigaliToday());
    return repo.history(widget.vehicleId, from: _days.first, to: _days.last);
  }

  void _reload() {
    if (mounted) setState(() => _history = _fetch());
  }

  Future<void> _removePayment(PaymentRow p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove this ${rwf(p.amount)} RWF payment?'),
        content: const Text('Use this only for a mistake. The days it paid will show as unpaid again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Palette.bad),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok == true) await repo.removePayment(p.id);
  }

  /// Lets the team choose which day a payment counts for first.
  Future<void> _pickPaymentDay(PaymentRow p, Vehicle v) async {
    final today = kigaliToday();
    final first = v.startDate.isAfter(today) ? today : v.startDate;
    var initial = p.forDate ?? dateOnly(toKigali(p.paidAt));
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(today)) initial = today;
    final day = await showDatePicker(
      context: context,
      helpText: 'Count this ${rwf(p.amount)} RWF for',
      initialDate: initial,
      firstDate: first,
      lastDate: today,
    );
    if (day == null || !mounted) return;
    await _savePaymentDay(p, dateOnly(day));
  }

  Future<void> _undoExcuse(ExcusedDay e) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Undo the excuse for ${shortDate(e.day)}?'),
        content: const Text('The day owes its amount again, as if it was never excused. The log keeps a record.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Undo')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final status = await repo.undoExcuse(e.id);
      messenger.showSnackBar(
        SnackBar(
          content: Text(switch (status) {
            'ok' => '${shortDate(e.day)} owes again.',
            'not_owner' => 'Only the owner can undo an excuse.',
            _ => 'It was already undone.',
          }),
        ),
      );
      _reload();
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't save. Check your connection and try again.")));
    }
  }

  void _edit(Vehicle v) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => VehicleFormScreen(repo: repo, vehicle: v),
    ),
  );

  /// "Count for an earlier bike…": the same driver's unpaid days on a bike he
  /// drove before get this payment first, oldest first.
  Future<void> _pickEarlierBike(PaymentRow p) async {
    final messenger = ScaffoldMessenger.of(context);
    final own = repo.assignments.where((a) => a.id == p.assignmentId).firstOrNull;
    final earlier = [
      for (final a in repo.assignments)
        if (own != null && a.driverId == own.driverId && a.id != own.id && a.startDate.isBefore(own.startDate)) a,
    ].reversed.toList();
    if (earlier.isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('This driver had no bike before this one.')));
      return;
    }
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text(
                'Count this ${rwf(p.amount)} RWF for an earlier bike',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '${own!.driverName}\'s unpaid days there are paid first, oldest first. Whatever is left goes to '
                'this bike as usual.',
                style: const TextStyle(fontSize: 13, color: Palette.ink2),
              ),
            ),
            for (final a in earlier)
              ListTile(
                leading: const Icon(Icons.two_wheeler),
                title: Text('${a.plate} · ${a.dates}'),
                subtitle: Text(a.owed > 0 ? 'Owes ${rwf(a.owed)} RWF (${daysWord(a.daysOwed)})' : 'Owes nothing'),
                selected: p.forAssignmentId == a.id,
                onTap: () => Navigator.pop(context, a.id),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    try {
      await repo.setPaymentForAssignment(p.id, choice);
      messenger.showSnackBar(const SnackBar(content: Text('Pays the earlier bike\'s days first.')));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't save. Check your connection and try again.")));
    }
  }

  Future<void> _ownerAction(String a, Vehicle v) async {
    final messenger = ScaffoldMessenger.of(context);
    switch (a) {
      case 'change':
        if (await showChangeDriverSheet(context, repo, v)) {
          messenger.showSnackBar(const SnackBar(content: Text('Driver changed.')));
        }
      case 'edit_driver':
        final d = repo.driver(repo.currentAssignment(v.id)?.driverId);
        if (d != null && await showEditDriverSheet(context, repo, d)) {
          messenger.showSnackBar(const SnackBar(content: Text('Driver saved.')));
        }
      case 'end':
        if (await confirmEndAssignment(context, repo, v)) {
          messenger.showSnackBar(const SnackBar(content: Text('Saved. The bike has no driver after that day.')));
        }
      case 'excuse':
        await showExcuseSheet(context, repo, v);
      default:
        await confirmDelete(context, repo, v);
    }
  }

  void _openDriver(String driverId) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DriverScreen(repo: repo, driverId: driverId),
    ),
  );

  /// "Count for arrears…": all arrears first (oldest first), or one arrears day the team picks.
  Future<void> _pickArrears(PaymentRow p, VehicleHistory h) async {
    final messenger = ScaffoldMessenger.of(context);
    final days = arrearsDays(
      p,
      [...h.open, ...h.dues.values],
      paidAtKigali: toKigali(p.paidAt),
      grace: repo.settings.grace,
    );
    if (days.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('No day was in arrears when this payment was sent. Use Count for a day… instead.'),
        ),
      );
      return;
    }
    final choice = await showModalBottomSheet<Object>(
      context: context,
      useSafeArea: true,
      backgroundColor: Palette.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text(
                'Count this ${rwf(p.amount)} RWF for arrears',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Whatever is left after it goes to the other days as usual.',
                style: TextStyle(fontSize: 13, color: Palette.ink2),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('All arrears, oldest first'),
              subtitle: Text('From ${shortDate(days.first)}, then today, then credit'),
              selected: p.forArrears && p.forDate == null,
              onTap: () => Navigator.pop(context, 'oldest'),
            ),
            const Divider(),
            for (final d in days.reversed)
              ListTile(
                leading: const Icon(Icons.event_busy_outlined),
                title: Text(longDate(d)),
                selected: p.forDate == d,
                onTap: () => Navigator.pop(context, d),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice is DateTime) return _savePaymentDay(p, choice);
    try {
      await repo.setPaymentForArrears(p.id);
      messenger.showSnackBar(const SnackBar(content: Text('Pays all arrears first, oldest first.')));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't save. Check your connection and try again.")));
    }
  }

  Future<void> _savePaymentDay(PaymentRow p, DateTime? day) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await repo.setPaymentDay(p.id, day);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            day == null ? 'The payment is placed automatically again.' : 'Counts for ${shortDate(day)} first.',
          ),
        ),
      );
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't save. Check your connection and try again.")));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: repo,
    builder: (context, _) {
      final v = repo.vehicles.where((x) => x.id == widget.vehicleId).firstOrNull;
      if (v == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('This vehicle was deleted.')),
        );
      }
      final today = kigaliToday();
      final current = repo.currentAssignment(v.id);
      final timeline = repo.assignmentsOfVehicle(v.id);
      return Scaffold(
        appBar: AppBar(
          title: PlateChip(v.plate),
          actions: [
            IconButton(tooltip: 'Edit vehicle', icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(v)),
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (a) => _ownerAction(a, v),
              itemBuilder: (_) => [
                // Owner only (the database refuses anyone else too).
                if (repo.isOwner) ...[
                  const PopupMenuItem(value: 'change', child: Text('Change driver…')),
                  if (current != null) const PopupMenuItem(value: 'edit_driver', child: Text('Edit driver…')),
                  if (current != null) const PopupMenuItem(value: 'end', child: Text('No driver from…')),
                ],
                if (repo.isOwner && v.frequency == Frequency.daily && current != null)
                  const PopupMenuItem(value: 'excuse', child: Text('Excuse days…')),
                const PopupMenuItem(
                  value: 'delete',
                  child: Text('Delete vehicle', style: TextStyle(color: Palette.bad)),
                ),
              ],
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: () async {
            _reload();
            await _history;
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              _Header(
                vehicle: v,
                current: current,
                driver: repo.driver(current?.driverId),
                onToggle: (on) => repo.setActive(v, on),
                onOpenDriver: current == null ? null : () => _openDriver(current.driverId),
              ),
              const SizedBox(height: 12),
              if (current == null)
                _NoDriverCard(isOwner: repo.isOwner, onChange: () => _ownerAction('change', v))
              else
                _OwesCard(
                  vehicle: v,
                  today: repo.today[v.id],
                  deadline: repo.settings.deadline,
                  onRecord: () => showRecordPayment(context, repo, v),
                  onMessage: () => showMessageDriver(context, repo, v),
                  onCall: () => callDriver(context, v, onEdit: () => _edit(v)),
                ),
              if (timeline.length > 1 || (timeline.isNotEmpty && current == null)) ...[
                const SizedBox(height: 12),
                DriversTimelineCard(assignments: timeline, onOpen: _openDriver),
              ],
              const SizedBox(height: 12),
              FutureBuilder<VehicleHistory>(
                future: _history,
                builder: (context, snap) {
                  if (snap.hasError) {
                    return const Card(
                      child: Padding(
                        padding: EdgeInsets.all(18),
                        child: Text("Couldn't load the history. Pull down to try again."),
                      ),
                    );
                  }
                  final h = snap.data;
                  if (h == null) {
                    return const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final selected = _selected ?? today;
                  return Column(
                    children: [
                      _CalendarCard(
                        vehicle: v,
                        days: _days,
                        history: h,
                        today: today,
                        selected: selected,
                        deadline: repo.settings.deadline,
                        cutoff: repo.settings.missedLabel,
                        onSelect: (d) => setState(() => _selected = d),
                        memberName: repo.memberName,
                        onUndoExcuse: repo.isOwner ? (e) => _undoExcuse(e) : null,
                      ),
                      if (h.excuses.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        _ExcuseLogCard(excuses: h.excuses, memberName: repo.memberName),
                      ],
                      const SizedBox(height: 12),
                      _PaymentsCard(
                        payments: h.payments,
                        repo: repo,
                        onRemove: _removePayment,
                        onPickDay: (p) => _pickPaymentDay(p, v),
                        onForArrears: (p) => _pickArrears(p, h),
                        onAutomatic: (p) => _savePaymentDay(p, null),
                        onEarlierBike: _pickEarlierBike,
                        showDriver: timeline.length > 1,
                      ),
                    ],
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

class _Header extends StatelessWidget {
  const _Header({required this.vehicle, required this.onToggle, this.current, this.driver, this.onOpenDriver});
  final Vehicle vehicle;
  final Assignment? current;
  final Driver? driver;
  final ValueChanged<bool> onToggle;
  final VoidCallback? onOpenDriver;

  @override
  Widget build(BuildContext context) {
    final v = vehicle;
    final a = current;
    if (a == null) {
      return const Padding(
        padding: EdgeInsets.only(bottom: 4),
        child: Text(
          'No driver',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Palette.ink2),
        ),
      );
    }
    final name = driver?.name ?? a.driverName;
    final phone = driver?.phone ?? v.phone;
    final names = driver?.momoUsernames ?? v.momoUsernames;
    final since = a.state == AssignmentState.upcoming
        ? 'starts ${shortDate(a.startDate)}'
        : 'since ${shortDate(a.startDate)} ${a.startDate.year}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: onOpenDriver,
          child: Row(
            children: [
              Flexible(
                child: Text(name, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              ),
              if (onOpenDriver != null) const Icon(Icons.chevron_right, color: Palette.ink2),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${phone.trim().isEmpty ? 'No phone number' : displayPhone(phone)} · $since',
          style: const TextStyle(fontSize: 14, color: Palette.ink2),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final u in names)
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
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(v.terms, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                ),
                Text(v.isActive ? 'Active' : 'Off', style: const TextStyle(fontSize: 13, color: Palette.ink2)),
                Switch(value: v.isActive, onChanged: onToggle),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _NoDriverCard extends StatelessWidget {
  const _NoDriverCard({required this.isOwner, required this.onChange});
  final bool isOwner;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'No payments are expected while the bike has no driver.',
            style: TextStyle(fontSize: 14, color: Palette.ink2, height: 1.4),
          ),
          if (isOwner) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onChange,
              icon: const Icon(Icons.person_add_alt_1_outlined, size: 20),
              label: const Text('Add a driver'),
            ),
          ] else
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('An owner adds the next driver.', style: TextStyle(fontSize: 13, color: Palette.ink2)),
            ),
        ],
      ),
    ),
  );
}

class _OwesCard extends StatelessWidget {
  const _OwesCard({
    required this.vehicle,
    required this.today,
    required this.deadline,
    required this.onRecord,
    required this.onMessage,
    required this.onCall,
  });
  final Vehicle vehicle;
  final VehicleToday? today;
  final String deadline;
  final VoidCallback onRecord;
  final VoidCallback onMessage;
  final VoidCallback onCall;

  @override
  Widget build(BuildContext context) {
    final v = vehicle;
    final t = today;
    final overdue = t?.overdue ?? 0;
    final leftNow = t != null && t.currentKind == 'due' ? t.currentDue - t.currentPaid : 0;
    final credit = t?.credit ?? 0;
    final dueWhen = v.frequency == Frequency.daily || t?.currentDueDate == null
        ? 'by $deadline'
        : 'on ${shortDate(t!.currentDueDate!)} by $deadline';

    final (label, amount, color, line) = overdue > 0
        ? (
            'Owes',
            overdue,
            Palette.bad,
            'Unpaid since ${shortDate(t!.oldestUnpaid!)}.${leftNow > 0 ? ' Plus ${rwf(leftNow)} due ${v.periodWord} $dueWhen.' : ''}',
          )
        : leftNow > 0
        ? ('Due ${v.periodWord}', leftNow, Palette.ink, 'Nothing owed from before. Due $dueWhen.')
        : credit > 0
        ? ('Credit', credit, Palette.ok, 'Paid ahead. It covers the next days automatically.')
        : ('Owes', 0, Palette.ok, v.isActive ? 'Nothing owed.' : 'Switched off. No payments expected.');

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionLabel(label),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  rwf(amount),
                  style: TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.5,
                    color: color,
                    fontFeatures: tabular,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  'RWF',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: color),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(line, style: const TextStyle(fontSize: 14, color: Palette.ink2, height: 1.4)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRecord,
              icon: const Icon(Icons.payments_outlined, size: 20),
              label: const Text('Record cash payment'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onMessage,
                    icon: const Icon(Icons.sms_outlined, size: 20),
                    label: const Text('Message driver'),
                  ),
                ),
                const SizedBox(width: 8),
                CallButton(onPressed: onCall),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CalendarCard extends StatelessWidget {
  const _CalendarCard({
    required this.vehicle,
    required this.days,
    required this.history,
    required this.today,
    required this.selected,
    required this.deadline,
    required this.cutoff,
    required this.onSelect,
    required this.memberName,
    this.onUndoExcuse,
  });

  final Vehicle vehicle;
  final List<DateTime> days;
  final VehicleHistory history;
  final DateTime today;
  final DateTime selected;
  final String deadline;
  final String cutoff;
  final ValueChanged<DateTime> onSelect;
  final String Function(String? memberId) memberName;

  /// Set for the owner: shows "Undo excuse" on an excused day.
  final ValueChanged<ExcusedDay>? onUndoExcuse;

  @override
  Widget build(BuildContext context) {
    final past = days.where((d) => !d.isAfter(today)).map((d) => history.dues[d]).whereType<DueRow>();
    int count(bool Function(DueStatus) f) => past.where((d) => f(d.status)).length;
    final (title, text) = describeDay(
      selected,
      history.dues[selected],
      history.payments,
      vehicle,
      today: today,
      deadline: deadline,
      cutoff: cutoff,
      excused: history.excuseOn(selected),
      memberName: memberName,
    );
    final excuse = history.excuseOn(selected);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text('Last 5 weeks', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const Spacer(),
                Text(
                  '${dateOnlyLabel(days.first)} – ${dateOnlyLabel(days.last)}',
                  style: const TextStyle(fontSize: 13, color: Palette.ink2),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final l in const ['M', 'T', 'W', 'T', 'F', 'S', 'S'])
                  Expanded(
                    child: Text(
                      l,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.ink3),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            for (var w = 0; w < 5; w++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    for (var i = 0; i < 7; i++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(left: i == 0 ? 0 : 6),
                          child: _DayButton(
                            day: days[w * 7 + i],
                            cell: calendarCell(
                              days[w * 7 + i],
                              history.dues[days[w * 7 + i]],
                              vehicle,
                              today,
                              excused: history.excuseOn(days[w * 7 + i]),
                            ),
                            selected: days[w * 7 + i] == selected,
                            onTap: () => onSelect(days[w * 7 + i]),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(color: Palette.ground, borderRadius: BorderRadius.circular(12)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(text, style: const TextStyle(fontSize: 13, color: Palette.ink2, height: 1.45)),
                  if (excuse != null && onUndoExcuse != null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(onPressed: () => onUndoExcuse!(excuse), child: const Text('Undo excuse')),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            const Wrap(
              spacing: 14,
              runSpacing: 8,
              children: [
                _Legend(DayCell.ok, 'On time'),
                _Legend(DayCell.late, 'Paid late'),
                _Legend(DayCell.part, 'Partly paid'),
                _Legend(DayCell.miss, 'Missed'),
                _Legend(DayCell.missPaid, 'Missed, paid later'),
                _Legend(DayCell.rest, 'Rest day'),
                _Legend(DayCell.excused, 'Excused'),
                _Legend(DayCell.due, 'Due today'),
              ],
            ),
            const Padding(padding: EdgeInsets.symmetric(vertical: 14), child: Divider()),
            Row(
              children: [
                _Stat('${count((s) => s == DueStatus.onTime)}', 'on time', Palette.ink),
                _Stat('${count((s) => s == DueStatus.late)}', 'paid late', Palette.warn),
                _Stat('${count((s) => s == DueStatus.missed)}', 'missed', Palette.bad),
                _Stat('${count((s) => s == DueStatus.partial)}', 'partial', Palette.warn),
                _Stat('${count((s) => s == DueStatus.rest)}', 'rest days', Palette.ink),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DayButton extends StatelessWidget {
  const _DayButton({required this.day, required this.cell, required this.selected, required this.onTap});
  final DateTime day;
  final DayCell cell;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (bg, fg, border) = switch (cell) {
      DayCell.ok => (Palette.ok, Colors.white, null),
      DayCell.late => (Palette.late, Palette.ink, null),
      DayCell.part => (Palette.warnBg, Palette.warn, Border.all(color: Palette.lateLine, width: 2)),
      DayCell.miss => (Palette.missFill, Palette.bad, Border.all(color: Palette.missLine, width: 2)),
      DayCell.missPaid => (Palette.surface, Palette.bad, Border.all(color: Palette.missLine, width: 2)),
      DayCell.rest => (Palette.rest, Palette.ink2, null),
      DayCell.excused => (Palette.excused, Palette.excusedInk, Border.all(color: Palette.excusedInk)),
      DayCell.due => (Palette.surface, Palette.ink, Border.all(color: Palette.ink, width: 2)),
      DayCell.none || DayCell.future => (Palette.surface, Palette.ink3, Border.all(color: Palette.control)),
    };
    return Semantics(
      button: true,
      selected: selected,
      label: '${weekdayLong[day.weekday - 1]} ${dateOnlyLabel(day)}: ${cell.name}',
      child: ExcludeSemantics(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              border: border,
              borderRadius: BorderRadius.circular(9),
              boxShadow: selected ? const [BoxShadow(color: Palette.blue, spreadRadius: 2.5)] : null,
            ),
            child: Text(
              '${day.day}',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend(this.cell, this.text);
  final DayCell cell;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _MiniSquare(cell),
      const SizedBox(width: 6),
      Text(
        text,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Palette.ink2),
      ),
    ],
  );
}

class _MiniSquare extends StatelessWidget {
  const _MiniSquare(this.cell);
  final DayCell cell;

  @override
  Widget build(BuildContext context) {
    final (bg, border) = switch (cell) {
      DayCell.ok => (Palette.ok, null),
      DayCell.late => (Palette.late, null),
      DayCell.part => (Palette.warnBg, Border.all(color: Palette.lateLine, width: 1.5)),
      DayCell.miss => (Palette.missFill, Border.all(color: Palette.missLine, width: 1.5)),
      DayCell.missPaid => (Palette.surface, Border.all(color: Palette.missLine, width: 1.5)),
      DayCell.rest => (Palette.rest, null),
      DayCell.excused => (Palette.excused, Border.all(color: Palette.excusedInk)),
      DayCell.due => (Palette.surface, Border.all(color: Palette.ink, width: 1.5)),
      DayCell.none || DayCell.future => (Palette.surface, Border.all(color: Palette.control)),
    };
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(color: bg, border: border, borderRadius: BorderRadius.circular(3)),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label, this.color);
  final String value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color, fontFeatures: tabular),
        ),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
      ],
    ),
  );
}

class _PaymentsCard extends StatelessWidget {
  const _PaymentsCard({
    required this.payments,
    required this.repo,
    required this.onRemove,
    required this.onPickDay,
    required this.onForArrears,
    required this.onAutomatic,
    required this.onEarlierBike,
    this.showDriver = false,
  });
  final List<PaymentRow> payments;
  final Repo repo;
  final ValueChanged<PaymentRow> onRemove;
  final ValueChanged<PaymentRow> onPickDay;
  final ValueChanged<PaymentRow> onForArrears;
  final ValueChanged<PaymentRow> onAutomatic;
  final ValueChanged<PaymentRow> onEarlierBike;

  /// The bike had more than one driver: say whose each payment is.
  final bool showDriver;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 4, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Payments', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          if (payments.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('No payments yet.', style: TextStyle(color: Palette.ink2)),
            ),
          for (final (i, p) in payments.indexed) ...[
            if (i > 0) const Padding(padding: EdgeInsets.only(right: 12), child: Divider()),
            _PaymentRowTile(
              payment: p,
              repo: repo,
              onRemove: () => onRemove(p),
              onPickDay: () => onPickDay(p),
              onForArrears: () => onForArrears(p),
              onAutomatic: () => onAutomatic(p),
              onEarlierBike: () => onEarlierBike(p),
              showDriver: showDriver,
            ),
          ],
        ],
      ),
    ),
  );
}

class _PaymentRowTile extends StatelessWidget {
  const _PaymentRowTile({
    required this.payment,
    required this.repo,
    required this.onRemove,
    required this.onPickDay,
    required this.onForArrears,
    required this.onAutomatic,
    required this.onEarlierBike,
    this.showDriver = false,
  });
  final PaymentRow payment;
  final Repo repo;
  final VoidCallback onRemove;
  final VoidCallback onPickDay;
  final VoidCallback onForArrears;
  final VoidCallback onAutomatic;
  final VoidCallback onEarlierBike;
  final bool showDriver;

  @override
  Widget build(BuildContext context) {
    final p = payment;
    final own = repo.assignments.where((a) => a.id == p.assignmentId).firstOrNull;
    final hadEarlier =
        own != null && repo.assignments.any((a) => a.driverId == own.driverId && a.startDate.isBefore(own.startDate));
    final earlierPlate = repo.assignments.where((a) => a.id == p.forAssignmentId).firstOrNull?.plate;
    final at = toKigali(p.paidAt);
    final (tag, tagBg, tagFg) = switch (p.source) {
      PaymentSource.momo => ('MoMo', const Color(0xFFFFF4C2), const Color(0xFF5C4A00)),
      PaymentSource.cash => ('Cash', Palette.okBg, Palette.ok),
      PaymentSource.other => ('Other', Palette.muteBg, Palette.ink2),
    };
    final meta = [
      if (showDriver && own != null) own.driverName,
      p.source == PaymentSource.momo
          ? 'FT ${p.txId ?? '-'} · held by ${repo.memberName(p.heldById)}'
          : 'Recorded by ${repo.memberName(p.recordedById)} · held by ${repo.memberName(p.heldById)}',
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '${shortDate(at)} · ${kigaliTime(p.paidAt)}',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: tagBg, borderRadius: BorderRadius.circular(6)),
                      child: Text(
                        tag,
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tagFg),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(p.coverText, style: const TextStyle(fontSize: 13, color: Palette.ink2)),
                if (p.placedByTeam)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      p.forAssignmentId != null
                          ? 'Pays his days on ${earlierPlate ?? 'an earlier bike'} first (picked by the team)'
                          : p.forDate != null
                          ? 'Counts for ${shortDate(p.forDate!)} first (picked by the team)'
                          : 'Pays arrears first, oldest first (picked by the team)',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.ink),
                    ),
                  ),
                const SizedBox(height: 2),
                Text(meta, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
                if ((p.note ?? '').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text('"${p.note}"', style: const TextStyle(fontSize: 12, color: Palette.ink2)),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              rwf(p.amount),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFeatures: tabular),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Payment actions',
            icon: const Icon(Icons.more_vert, size: 20, color: Palette.ink2),
            onSelected: (action) => switch (action) {
              'day' => onPickDay(),
              'arrears' => onForArrears(),
              'auto' => onAutomatic(),
              'earlier' => onEarlierBike(),
              _ => onRemove(),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'day', child: Text('Count for a day…')),
              const PopupMenuItem(value: 'arrears', child: Text('Count for arrears…')),
              if (hadEarlier) const PopupMenuItem(value: 'earlier', child: Text('Count for an earlier bike…')),
              if (p.placedByTeam) const PopupMenuItem(value: 'auto', child: Text('Place automatically')),
              const PopupMenuItem(
                value: 'remove',
                child: Text('Remove payment', style: TextStyle(color: Palette.bad)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Who excused which days, when and why; undone ones stay, marked.
class _ExcuseLogCard extends StatelessWidget {
  const _ExcuseLogCard({required this.excuses, required this.memberName});
  final List<ExcusedDay> excuses;
  final String Function(String? memberId) memberName;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Excused days', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          for (final e in excuses.take(30))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${shortDate(e.day)} · ${excuseLabel(e.reason, e.kind)}${e.live ? '' : ' · undone'}',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: e.live ? Palette.ink : Palette.ink2,
                      decoration: e.live ? null : TextDecoration.lineThrough,
                    ),
                  ),
                  Text(excuseLogLine(e, memberName), style: const TextStyle(fontSize: 12, color: Palette.ink2)),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}
