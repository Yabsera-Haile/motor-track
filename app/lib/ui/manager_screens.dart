// The screens a manager sees, on the phone and on the website: Home, a
// driver's page with the calendar, Reports and Alerts; Call and Message
// drivers. No amount is ever loaded, so none can be shown.
//
// Shared with the website (lib/main_web.dart), so this file must never import
// lib/reader, lib/push or data/repo.dart (test/web_imports_test.dart checks it).
// The phone's shell and Settings are in manager_shell.dart.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/card_state.dart';
import '../data/history.dart' show calendarDays;
import '../data/manager.dart';
import '../data/messages.dart' show smsUri;
import '../data/models.dart' show DueStatus;
import '../data/manager_repo.dart';
import '../data/phone.dart';
import '../format.dart';
import '../prefs.dart';
import '../theme.dart';
import 'report_card.dart';
import 'call_driver.dart';
import 'vehicle_card.dart' show DayStrip, StatusPill, toneText;

// ------------------------------------------------------------------- Home

class ManagerHomeScreen extends StatefulWidget {
  const ManagerHomeScreen({super.key, required this.repo});
  final ManagerRepo repo;

  @override
  State<ManagerHomeScreen> createState() => _ManagerHomeScreenState();
}

class _ManagerHomeScreenState extends State<ManagerHomeScreen> {
  bool _notPaidOnly = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.repo,
    builder: (context, _) {
      final repo = widget.repo;
      final today = kigaliToday();
      final now = kigaliNow();
      final states = {
        for (final b in repo.bikes)
          b.id: describeManagerCard(
            b,
            deadline: repo.settings.deadline,
            today: today,
            now: now,
            grace: repo.settings.grace,
          ),
      };
      final shown = repo.bikes
          .where((b) => !_notPaidOnly || isNotPaidYet(b.asVehicle, states[b.id]!.kind) || b.owed.isNotEmpty)
          .toList();
      return Scaffold(
        appBar: AppBar(
          title: Text(headerDate(today)),
          actions: [
            if (managerOnWeb) IconButton(tooltip: 'Refresh', onPressed: repo.load, icon: const Icon(Icons.refresh)),
            IconButton(
              tooltip: 'Alerts',
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ManagerAlertsScreen(repo: repo))),
              icon: Badge(
                isLabelVisible: repo.openAlerts > 0,
                label: Text('${repo.openAlerts}'),
                child: const Icon(Icons.notifications_outlined),
              ),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: repo.load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              if (repo.loadError != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(repo.loadError!, style: const TextStyle(color: Palette.bad)),
                ),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('All'),
                    selected: !_notPaidOnly,
                    onSelected: (_) => setState(() => _notPaidOnly = false),
                  ),
                  ChoiceChip(
                    label: const Text('Not paid'),
                    selected: _notPaidOnly,
                    onSelected: (_) => setState(() => _notPaidOnly = true),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (shown.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('Nothing to show.', style: TextStyle(color: Palette.ink2)),
                ),
              for (final b in shown)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: ManagerBikeCard(
                    bike: b,
                    state: states[b.id]!,
                    today: today,
                    onOpen: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ManagerBikeScreen(repo: repo, bikeId: b.id),
                      ),
                    ),
                    onCall: () => contactDriver(context, b),
                    onMessage: () => showManagerMessage(context, b),
                  ),
                ),
              if (repo.formerDrivers.isNotEmpty) ...[
                const SizedBox(height: 14),
                const SectionLabel('Former drivers'),
                const SizedBox(height: 4),
                for (final d in repo.formerDrivers)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${d.name} – ${owesDays(d.daysOwed)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      [
                        if (d.lastPlate != null) 'Drove ${d.lastPlate}',
                        if (d.lastEndDate != null) 'until ${shortDate(d.lastEndDate!)}',
                      ].join(' '),
                    ),
                  ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class ManagerBikeCard extends StatelessWidget {
  const ManagerBikeCard({
    super.key,
    required this.bike,
    required this.state,
    required this.today,
    required this.onOpen,
    required this.onCall,
    required this.onMessage,
  });
  final ManagerBike bike;
  final CardState state;
  final DateTime today;
  final VoidCallback onOpen;
  final VoidCallback onCall;
  final VoidCallback onMessage;

  @override
  Widget build(BuildContext context) => Card(
    child: InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${bike.plate} · ${bike.hasDriver ? bike.driverName : 'No driver'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  onPressed: onMessage,
                  tooltip: 'Message ${bike.driverName}',
                  icon: const Icon(Icons.sms_outlined),
                ),
                IconButton(
                  onPressed: onCall,
                  tooltip: 'Call ${bike.driverName}',
                  icon: const Icon(Icons.call_outlined),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        StatusPill(state: state),
                        const SizedBox(height: 6),
                        Text(
                          state.note,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: toneText(state.noteTone, muted: true),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  DayStrip(days: managerLastSeven(bike.last7, today), today: today),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

// ------------------------------------------------------------- Driver page

class ManagerBikeScreen extends StatefulWidget {
  const ManagerBikeScreen({super.key, required this.repo, required this.bikeId});
  final ManagerRepo repo;
  final String bikeId;

  @override
  State<ManagerBikeScreen> createState() => _ManagerBikeScreenState();
}

class _ManagerBikeScreenState extends State<ManagerBikeScreen> {
  late final List<DateTime> _days = calendarDays(kigaliToday());
  late Future<(Map<DateTime, ManagerDay>, List<DateTime>)> _data = _load();
  DateTime? _selected;

  /// null: the last 5 weeks as a calendar grid; otherwise a longer period as day squares.
  ManagerPeriod? _period;
  (DateTime, DateTime)? _custom;

  (DateTime, DateTime) get _calendarRange => _period == null
      ? (_days.first, _days.last)
      : managerRange(
          _period!,
          kigaliToday(),
          firstDay: widget.repo.bike(widget.bikeId)?.startDate ?? kigaliToday(),
          custom: _custom,
        );

  Future<(Map<DateTime, ManagerDay>, List<DateTime>)> _load() async {
    final (from, to) = _calendarRange;
    return (await widget.repo.calendar(widget.bikeId, from, to), await widget.repo.paymentTimes(widget.bikeId));
  }

  Future<void> _pickPeriod(ManagerPeriod? p) async {
    if (p == ManagerPeriod.custom) {
      final start = widget.repo.bike(widget.bikeId)?.startDate ?? kigaliToday();
      final r = await showDateRangePicker(context: context, firstDate: start, lastDate: kigaliToday());
      if (r == null) return;
      _custom = (dateOnly(r.start), dateOnly(r.end));
    }
    setState(() {
      _period = p;
      _selected = null;
      _data = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repo;
    final b = repo.bike(widget.bikeId);
    if (b == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('This bike is no longer listed.')),
      );
    }
    final today = kigaliToday();
    final state = describeManagerCard(
      b,
      deadline: repo.settings.deadline,
      today: today,
      now: kigaliNow(),
      grace: repo.settings.grace,
    );
    return Scaffold(
      appBar: AppBar(title: Text(b.plate)),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => _data = _load());
          await repo.load();
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            Text(
              b.hasDriver ? b.driverName : 'No driver',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: b.hasDriver ? null : Palette.ink2),
            ),
            const SizedBox(height: 4),
            Text(
              b.phone.isEmpty ? 'No phone number' : b.phone,
              style: const TextStyle(fontSize: 14, color: Palette.ink2),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: StatusPill(state: state),
                    ),
                    const SizedBox(height: 8),
                    Text(state.note, style: TextStyle(fontSize: 14, color: toneText(state.noteTone, muted: true))),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => showManagerMessage(context, b),
                            icon: const Icon(Icons.sms_outlined, size: 20),
                            label: const Text('Message driver'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CallButton(onPressed: () => contactDriver(context, b)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (b.drivers.length > 1 || (b.drivers.isNotEmpty && !b.hasDriver)) ...[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text('Drivers', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      for (final d in b.drivers)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text('${d.dates} · ${owesDays(d.daysOwed)}'),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            FutureBuilder(
              future: _data,
              builder: (context, snap) {
                if (snap.hasError) return const Text("Couldn't load the calendar. Pull down to try again.");
                final data = snap.data;
                if (data == null) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final (calendar, times) = data;
                final selected = _selected ?? today;
                final day = calendar[selected];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                ChoiceChip(
                                  label: const Text('Last 5 weeks'),
                                  selected: _period == null,
                                  onSelected: (_) => _pickPeriod(null),
                                ),
                                for (final p in ManagerPeriod.values)
                                  ChoiceChip(
                                    label: Text(p.label),
                                    selected: _period == p,
                                    onSelected: (_) => _pickPeriod(p),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            if (_period != null)
                              Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                children: [
                                  for (final d in calendar.values.toList()..sort((a, b) => a.date.compareTo(b.date)))
                                    GestureDetector(
                                      onTap: () => setState(() => _selected = d.date),
                                      child: Container(
                                        width: 16,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: _cellColor(d.cell),
                                          borderRadius: BorderRadius.circular(3),
                                          // Selected: blue. Missed, paid later: a red outline instead of solid red.
                                          border: d.date == selected
                                              ? Border.all(color: Palette.blue, width: 2)
                                              : d.cell == DayCell.missPaid
                                              ? Border.all(color: Palette.missLine, width: 2)
                                              : null,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            if (_period == null)
                              for (var w = 0; w < 5; w++)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Row(
                                    children: [
                                      for (var i = 0; i < 7; i++)
                                        Expanded(
                                          child: Padding(
                                            padding: EdgeInsets.only(left: i == 0 ? 0 : 6),
                                            child: _DaySquare(
                                              day: _days[w * 7 + i],
                                              cell: calendar[_days[w * 7 + i]] == null
                                                  ? (_days[w * 7 + i].isAfter(today) ? DayCell.future : DayCell.none)
                                                  : calendar[_days[w * 7 + i]]!.cell,
                                              selected: _days[w * 7 + i] == selected,
                                              onTap: () => setState(() => _selected = _days[w * 7 + i]),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                            const SizedBox(height: 8),
                            Text(
                              '${weekdayShort[selected.weekday - 1]} ${shortDate(selected)} · ${managerDayLabel(day)}',
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('Payments', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 6),
                            if (times.isEmpty) const Text('No payments yet.', style: TextStyle(color: Palette.ink2)),
                            for (final t in times.take(30))
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  '${shortDate(toKigali(t))} · ${kigaliTime(t)}',
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ),
                          ],
                        ),
                      ),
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

/// The fill colour of a small day square (longer calendar periods).
Color _cellColor(DayCell c) => switch (c) {
  DayCell.ok => Palette.ok,
  DayCell.late => Palette.late,
  DayCell.part => Palette.lateLine,
  DayCell.miss => Palette.missLine,
  DayCell.missPaid => Palette.surface,
  DayCell.rest => Palette.rest,
  DayCell.excused => Palette.excusedInk,
  DayCell.due => Palette.ink,
  DayCell.none || DayCell.future => Palette.control,
};

/// "Paid on time", "Partly paid", "Excused · Sick"… for a tapped day.
String managerDayLabel(ManagerDay? d) {
  if (d == null) return 'Nothing due';
  return switch (d.status) {
    DueStatus.onTime => 'Paid on time',
    DueStatus.late => 'Paid late',
    DueStatus.partialOpen => 'Partly paid, still open',
    DueStatus.partial => 'Partly paid',
    DueStatus.open => 'Not paid yet',
    DueStatus.missed when d.paidLaterAt != null =>
      'Missed · paid ${shortDate(toKigali(d.paidLaterAt!))} ${kigaliTime(d.paidLaterAt!)}',
    DueStatus.missed => 'Missed',
    DueStatus.rest => 'Rest day',
    DueStatus.excused => 'Excused · ${d.excuseReason?.label ?? 'Other'}',
    DueStatus.writtenOff => 'Written off',
  };
}

class _DaySquare extends StatelessWidget {
  const _DaySquare({required this.day, required this.cell, required this.selected, required this.onTap});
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
      label: '${weekdayLong[day.weekday - 1]} ${shortDate(day)}: ${cell.name}',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: AspectRatio(
          aspectRatio: 1,
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
              border: selected ? Border.all(color: Palette.blue, width: 3) : border,
            ),
            child: Text(
              '${day.day}',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- Reports

class ManagerReportsScreen extends StatefulWidget {
  const ManagerReportsScreen({super.key, required this.repo, required this.visible});
  final ManagerRepo repo;
  final bool visible;

  @override
  State<ManagerReportsScreen> createState() => _ManagerReportsScreenState();
}

class _ManagerReportsScreenState extends State<ManagerReportsScreen> {
  ManagerPeriod _period = ManagerPeriod.thisMonth;
  (DateTime, DateTime)? _custom;
  Future<List<ManagerReportRow>>? _rows;

  (DateTime, DateTime) get _range =>
      managerRange(_period, kigaliToday(), firstDay: firstBikeStart(widget.repo.bikes), custom: _custom);

  Future<List<ManagerReportRow>> _load() {
    final (from, to) = _range;
    return widget.repo.report(from, to);
  }

  Future<void> _pick(ManagerPeriod p) async {
    if (p == ManagerPeriod.custom) {
      final today = kigaliToday();
      final r = await showDateRangePicker(
        context: context,
        firstDate: firstBikeStart(widget.repo.bikes),
        lastDate: today,
        initialDateRange: DateTimeRange(start: _range.$1, end: _range.$2),
      );
      if (r == null) return;
      _custom = (dateOnly(r.start), dateOnly(r.end));
    }
    setState(() {
      _period = p;
      _rows = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.visible) _rows ??= _load();
    final (from, to) = _range;
    return Scaffold(
      appBar: AppBar(title: const Text('Reports')),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => _rows = _load());
          await _rows;
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            ManagerPeriodChips(selected: _period, onSelected: _pick),
            const SizedBox(height: 6),
            Text(
              '${shortDate(from)} to ${shortDate(to)}. In percent of the days due; rest and excused days don\'t count.',
              style: const TextStyle(fontSize: 13, color: Palette.ink2),
            ),
            const SizedBox(height: 10),
            FutureBuilder<List<ManagerReportRow>>(
              future: _rows,
              builder: (context, snap) {
                if (snap.hasError) return const Text("Couldn't load the report. Pull down to try again.");
                final rows = snap.data;
                if (rows == null) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                return Column(children: [for (final r in rows) _ReportCard(row: r)]);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// The earliest start among the bikes (for All time); today if there are none.
DateTime firstBikeStart(List<ManagerBike> bikes) =>
    bikes.isEmpty ? kigaliToday() : bikes.map((b) => b.startDate).reduce((a, b) => a.isBefore(b) ? a : b);

/// This week · This month · Last 3 months · Last 12 months · All time · Custom.
class ManagerPeriodChips extends StatelessWidget {
  const ManagerPeriodChips({super.key, required this.selected, required this.onSelected});
  final ManagerPeriod selected;
  final ValueChanged<ManagerPeriod> onSelected;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final p in ManagerPeriod.values)
        ChoiceChip(label: Text(p.label), selected: selected == p, onSelected: (_) => onSelected(p)),
    ],
  );
}

String pct(int? p) => p == null ? '–' : '$p%';

/// A bike in the manager's report, split by the drivers of the period:
/// percentages only, worked out per driver.
class _ReportCard extends StatelessWidget {
  const _ReportCard({required this.row});
  final ManagerReportRow row;

  @override
  Widget build(BuildContext context) {
    final today = kigaliToday();
    final spells = [for (final d in row.drivers) d.spell];
    final several = row.drivers.length >= 2;
    final top = row.topRates;
    final shades = spellShades(spells);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SpellTitle(header: row.header, switchedOff: !row.isActive && row.currentDriverName != null),
            const SizedBox(height: 10),
            // Several drivers: only the bike's Collected here; each driver's own rates below.
            Row(
              children: several
                  ? [_Pct('Collected', top.collectionPct), const Spacer(flex: 3)]
                  : [
                      _Pct('Collected', top.collectionPct),
                      _Pct('On time', top.onTimePct),
                      _Pct('Late', top.latePct),
                      _Pct('Missed', top.missedPct, bad: true),
                    ],
            ),
            if (several) ...[
              const SizedBox(height: 8),
              for (final d in row.drivers)
                SpellRow(
                  spell: d.spell,
                  today: today,
                  shade: shades[d.spell.assignmentId],
                  figures: d.days == 0
                      ? const []
                      : [
                          ('Collected', pctOrDash(d.rates.collectionPct), false),
                          ('On time', pctOrDash(d.rates.onTimePct), false),
                          ('Late', pctOrDash(d.rates.latePct), false),
                          ('Missed', pctOrDash(d.rates.missedPct), (d.rates.missedPct ?? 0) > 0),
                        ],
                  note: d.paybackOnly ? 'Paid in this period for earlier days' : null,
                ),
            ],
            if (row.weekly.length > 1) ...[
              const SizedBox(height: 12),
              StackedWeekBars(weeks: row.weekly, spells: spells),
            ],
          ],
        ),
      ),
    );
  }
}

class _Pct extends StatelessWidget {
  const _Pct(this.label, this.value, {this.bad = false});
  final String label;
  final int? value;
  final bool bad;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          pct(value),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            fontFeatures: tabular,
            color: bad && (value ?? 0) > 0 ? Palette.bad : Palette.ink,
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
      ],
    ),
  );
}

// ----------------------------------------------------------------- Alerts

class ManagerAlertsScreen extends StatefulWidget {
  const ManagerAlertsScreen({super.key, required this.repo});
  final ManagerRepo repo;

  @override
  State<ManagerAlertsScreen> createState() => _ManagerAlertsScreenState();
}

class _ManagerAlertsScreenState extends State<ManagerAlertsScreen> {
  @override
  void initState() {
    super.initState();
    AppPrefs.alertsSeenAt = DateTime.now().toUtc();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.repo,
    builder: (context, _) {
      final alerts = widget.repo.alerts;
      return Scaffold(
        appBar: AppBar(title: const Text('Alerts')),
        body: RefreshIndicator(
          onRefresh: widget.repo.load,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              if (alerts.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No alerts.', style: TextStyle(color: Palette.ink2)),
                ),
              for (final a in alerts)
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    leading: Icon(
                      a.type == 'short_deadline' ? Icons.schedule : Icons.event_busy,
                      color: a.resolvedAt == null ? Palette.bad : Palette.ink2,
                    ),
                    title: Text(a.title),
                    subtitle: Text(
                      '${a.body}\n${shortDate(toKigali(a.createdAt))} ${kigaliTime(a.createdAt)}'
                      '${a.resolvedAt == null ? '' : ' · resolved'}',
                    ),
                    isThreeLine: true,
                    onTap: a.vehicleId == null || widget.repo.bike(a.vehicleId) == null
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => ManagerBikeScreen(repo: widget.repo, bikeId: a.vehicleId!),
                            ),
                          ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------- Message

/// "Message driver" for a manager: days, never amounts. Opens the SMS app; nothing is sent automatically.
Future<void> showManagerMessage(BuildContext context, ManagerBike b) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Palette.surface,
  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
  builder: (_) => _ManagerMessageSheet(bike: b),
);

class _ManagerMessageSheet extends StatefulWidget {
  const _ManagerMessageSheet({required this.bike});
  final ManagerBike bike;

  @override
  State<_ManagerMessageSheet> createState() => _ManagerMessageSheetState();
}

class _ManagerMessageSheetState extends State<_ManagerMessageSheet> {
  late String _lang = AppPrefs.messageLanguage ?? 'both';
  late final _text = TextEditingController(text: managerMessage(widget.bike, kigaliToday(), language: _lang));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final messenger = ScaffoldMessenger.of(context);
    final phone = widget.bike.phone.trim();
    if (phone.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text('${widget.bike.plate} has no phone number.')));
      return;
    }
    final ok = await launchUrl(smsUri(phone, _text.text), mode: LaunchMode.externalApplication);
    if (!ok) messenger.showSnackBar(const SnackBar(content: Text("Couldn't open the SMS app.")));
    if (ok && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Message ${widget.bike.driverName}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'both', label: Text('Both')),
              ButtonSegment(value: 'kinyarwanda', label: Text('Kinyarwanda')),
              ButtonSegment(value: 'english', label: Text('English')),
            ],
            selected: {_lang},
            onSelectionChanged: (s) => setState(() {
              _lang = s.first;
              AppPrefs.messageLanguage = _lang;
              _text.text = managerMessage(widget.bike, kigaliToday(), language: _lang);
            }),
          ),
          const SizedBox(height: 12),
          TextField(controller: _text, minLines: 4, maxLines: 10),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _open,
            icon: const Icon(Icons.sms_outlined),
            label: const Text('Open in SMS app'),
          ),
          if (managerOnWeb) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _copy(context, _text.text, 'Message copied.'),
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy message'),
                  ),
                ),
                if (normalizePhone(widget.bike.phone) case final n?) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _copy(context, n, 'Number copied.'),
                      icon: const Icon(Icons.copy, size: 18),
                      label: Text(displayPhone(n)),
                    ),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 6),
          const Text(
            'Nothing is sent until you press send there.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Palette.ink2),
          ),
        ],
      ),
    ),
  );
}

// ------------------------------------------------------------ Call, on the web

/// On the website: Call shows the number with a Copy button (a computer has
/// no phone app), plus a tel: link for phone browsers. Tests switch it on.
bool managerOnWeb = kIsWeb;

/// "Call": the phone's dialer in the app; the number, tel: link and Copy on the website.
Future<void> contactDriver(BuildContext context, ManagerBike b) async {
  if (!managerOnWeb) return callDriver(context, b.asVehicle);
  final number = normalizePhone(b.phone);
  if (number == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          b.phone.trim().isEmpty
              ? '${b.plate} has no phone number.'
              : '${b.plate}\'s phone number (${b.phone.trim()}) isn\'t complete.',
        ),
      ),
    );
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Call ${b.driverName}'),
      content: SelectableText(
        displayPhone(number),
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, fontFeatures: tabular),
      ),
      actions: [
        TextButton.icon(
          onPressed: () => _copy(context, number, 'Number copied.'),
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('Copy'),
        ),
        FilledButton.icon(
          onPressed: () async {
            final ok = await launchUrl(Uri(scheme: 'tel', path: number));
            if (!ok && context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('No phone app here. Copy the number instead.')));
            }
          },
          icon: const Icon(Icons.call_outlined, size: 18),
          label: const Text('Call'),
        ),
      ],
    ),
  );
}

Future<void> _copy(BuildContext context, String text, String done) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
}
