import 'package:flutter/material.dart';

import '../data/card_state.dart' show DayCell, dayCell;
import '../data/owner_reports.dart';
import '../data/repo.dart';
import '../data/spells.dart';
import '../format.dart';
import '../theme.dart';
import 'day_squares.dart';
import 'report_card.dart' show SpellTag;

/// Reports → Payment reports (owners and members): the fleet week over week,
/// drivers ranked by on-time rate, a driver's detail, and arrears.
class PaymentReportsScreen extends StatefulWidget {
  const PaymentReportsScreen({super.key, required this.repo});
  final Repo repo;

  @override
  State<PaymentReportsScreen> createState() => _PaymentReportsScreenState();
}

class _PaymentReportsScreenState extends State<PaymentReportsScreen> {
  String _grain = 'week';
  late Future<(List<PeriodRow>, List<ArrearsRow>)> _data = _load();

  (DateTime, DateTime) get _range {
    final today = kigaliToday();
    if (_grain == 'month') return (DateTime(today.year, today.month - 5), today);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    return (monday.subtract(const Duration(days: 7 * 7)), today);
  }

  Future<(List<PeriodRow>, List<ArrearsRow>)> _load() async {
    final (from, to) = _range;
    return (
      await widget.repo.ownerReport(from, to, grain: _grain),
      await widget.repo.ownerArrears(since: kigaliToday().subtract(const Duration(days: 30))),
    );
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Payment reports'),
        bottom: const TabBar(
          tabs: [
            Tab(text: 'Fleet'),
            Tab(text: 'Ranking'),
            Tab(text: 'Arrears'),
          ],
        ),
      ),
      body: FutureBuilder(
        future: _data,
        builder: (context, snap) {
          if (snap.hasError) return const Center(child: Text("Couldn't load the reports. Pull down to try again."));
          final data = snap.data;
          if (data == null) return const Center(child: CircularProgressIndicator());
          final (rows, arrears) = data;
          Future<void> refresh() async {
            setState(() => _data = _load());
            await _data;
          }

          final grain = Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'week', label: Text('Last 8 weeks')),
                ButtonSegment(value: 'month', label: Text('Last 6 months')),
              ],
              selected: {_grain},
              onSelectionChanged: (s) => setState(() {
                _grain = s.first;
                _data = _load();
              }),
            ),
          );
          return TabBarView(
            children: [
              RefreshIndicator(
                onRefresh: refresh,
                child: _FleetTab(rows: rows, header: grain, grain: _grain),
              ),
              RefreshIndicator(
                onRefresh: refresh,
                child: _RankingTab(rows: rows, header: grain, onOpen: (d) => _openDriver(context, d)),
              ),
              RefreshIndicator(
                onRefresh: refresh,
                child: _ArrearsTab(rows: arrears),
              ),
            ],
          );
        },
      ),
    ),
  );

  void _openDriver(BuildContext context, DriverTotal d) {
    final (from, to) = _range;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DriverReportScreen(repo: widget.repo, driver: d, from: from, to: to, grain: _grain),
      ),
    );
  }
}

String periodLabel(DateTime start, String grain) => grain == 'month'
    ? '${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][start.month - 1]} ${start.year}'
    : 'Week of ${shortDate(start)}';

String pctText(int? p) => p == null ? '–' : '$p%';

class _FleetTab extends StatelessWidget {
  const _FleetTab({required this.rows, required this.header, required this.grain});
  final List<PeriodRow> rows;
  final Widget header;
  final String grain;

  @override
  Widget build(BuildContext context) {
    final periods = fleetByPeriod(rows).reversed.toList(); // newest first
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        header,
        for (final (i, p) in periods.indexed)
          Card(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(periodLabel(p.start, grain), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _Figure(
                        'Collected',
                        pctText(p.collectionPct),
                        trend(p.collectionPct, i + 1 < periods.length ? periods[i + 1].collectionPct : null),
                      ),
                      _Figure(
                        'On time',
                        pctText(p.onTimePct),
                        trend(p.onTimePct, i + 1 < periods.length ? periods[i + 1].onTimePct : null),
                      ),
                      _Figure(
                        'Arrears at end',
                        rwf(p.arrearsEnd),
                        trend(i + 1 < periods.length ? periods[i + 1].arrearsEnd : null, p.arrearsEnd),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${rwf(p.collected)} of ${rwf(p.expected)} RWF · arrears +${rwf(p.arrearsAdded)} / −${rwf(p.arrearsPaid)} paid off',
                    style: const TextStyle(fontSize: 12, color: Palette.ink2),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// ▲ / ▼ against the period before ([before] null: no arrow). For arrears, pass (before, now) swapped: less is better.
String trend(int? now, int? before) {
  if (now == null || before == null || now == before) return '';
  return now > before ? ' ▲' : ' ▼';
}

class _Figure extends StatelessWidget {
  const _Figure(this.label, this.value, this.arrow);
  final String label;
  final String value;
  final String arrow;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: value,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, fontFeatures: tabular),
            children: [
              TextSpan(
                text: arrow,
                style: TextStyle(fontSize: 13, color: arrow.contains('▲') ? Palette.ok : Palette.bad),
              ),
            ],
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
      ],
    ),
  );
}

class _RankingTab extends StatelessWidget {
  const _RankingTab({required this.rows, required this.header, required this.onOpen});
  final List<PeriodRow> rows;
  final Widget header;
  final ValueChanged<DriverTotal> onOpen;

  @override
  Widget build(BuildContext context) {
    final sections = rankingSections(rows);
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        header,
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text(
            "By on-time rate. Excused, rest and still-open days don't count.",
            style: TextStyle(fontSize: 13, color: Palette.ink2),
          ),
        ),
        for (final (i, d) in sections.ranked.indexed) _DriverCard(d, leading: Text('${i + 1}'), onOpen: onOpen),
        for (final d in sections.noDays) _DriverCard(d, onOpen: onOpen),
        if (sections.former.isNotEmpty) ...[
          heading('Former drivers'),
          for (final d in sections.former) _DriverCard(d, onOpen: onOpen),
        ],
      ],
    );
  }
}

/// One driver in the ranking. [leading]: his rank; null: unranked (former, or no days yet).
class _DriverCard extends StatelessWidget {
  const _DriverCard(this.d, {required this.onOpen, this.leading});
  final DriverTotal d;
  final ValueChanged<DriverTotal> onOpen;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final noDays = d.settled == 0;
    final owes = d.stillOwes == null ? '' : ' · ${d.stillOwes}';
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ListTile(
        onTap: () => onOpen(d),
        leading: leading == null
            ? const CircleAvatar(backgroundColor: Palette.muteBg, child: Icon(Icons.person_outline, size: 20))
            : CircleAvatar(child: leading),
        title: Row(
          children: [
            Flexible(
              child: Text(
                '${d.plate} · ${d.driverName}${d.isActive || d.spell?.isFormer == true ? '' : ' (off)'}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (d.spell != null && !d.spell!.isCurrent) ...[const SizedBox(width: 8), SpellTag(d.spell!.tag)],
          ],
        ),
        subtitle: Text(
          noDays
              ? [
                      if (d.spell != null) d.spell!.spanText(kigaliToday()),
                      d.spell?.isFormer == true ? 'No days in this period' : 'No days yet',
                    ].join(' · ') +
                    owes
              : '${d.spell == null ? '' : '${d.spell!.spanText(kigaliToday())} · '}'
                    '${d.onTime} on time · ${d.late} late · ${d.partial} partial · ${d.missed} missed'
                    ' · streak ${d.onTimeStreak}'
                    '${d.forgivenDays + d.postponedDays > 0 ? ' · excused ${d.forgivenDays} forgiven, ${d.postponedDays} postponed' : ''}'
                    '$owes',
        ),
        trailing: noDays
            ? null
            : Text(pctText(d.onTimePct), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      ),
    );
  }
}

class _ArrearsTab extends StatelessWidget {
  const _ArrearsTab({required this.rows});
  final List<ArrearsRow> rows;

  @override
  Widget build(BuildContext context) {
    // A former driver who owes nothing and paid nothing back isn't news.
    final sorted = sortArrears([
      for (final r in rows)
        if (!r.ended || r.owed > 0 || r.paidBack > 0) r,
    ]);
    final total = sorted.fold(0, (t, r) => t + r.owed);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Text('Owed now: ${rwf(total)} RWF', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const Text(
          'Paid back is what reached days already in arrears, in the last 30 days.',
          style: TextStyle(fontSize: 13, color: Palette.ink2),
        ),
        const SizedBox(height: 8),
        for (final r in sorted)
          Card(
            margin: const EdgeInsets.only(top: 8),
            child: ListTile(
              title: Text(r.title),
              subtitle: Text(
                r.owed == 0
                    ? 'Nothing owed · paid back ${rwf(r.paidBack)} (${r.daysCleared} day${r.daysCleared == 1 ? '' : 's'} cleared)'
                    : '${r.daysOwed} day${r.daysOwed == 1 ? '' : 's'} · oldest ${shortDate(r.oldestDay!)}, '
                          '${r.oldestAgeDays} day${r.oldestAgeDays == 1 ? '' : 's'} ago · paid back ${rwf(r.paidBack)}',
              ),
              trailing: Text(
                rwf(r.owed),
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: r.owed > 0 ? Palette.bad : Palette.ink2,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// One driver: totals, the coloured calendar of the range, and the trend per week or month.
class DriverReportScreen extends StatelessWidget {
  const DriverReportScreen({
    super.key,
    required this.repo,
    required this.driver,
    required this.from,
    required this.to,
    required this.grain,
  });
  final Repo repo;
  final DriverTotal driver;
  final DateTime from;
  final DateTime to;
  final String grain;

  @override
  Widget build(BuildContext context) {
    final d = driver;
    final periods = [...d.rows]..sort((a, b) => b.start.compareTo(a.start));
    return Scaffold(
      appBar: AppBar(title: Text(d.plate)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Row(
            children: [
              Flexible(
                child: Text(d.driverName, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
              ),
              if (d.spell != null) ...[const SizedBox(width: 8), SpellTag(d.spell!.tag)],
            ],
          ),
          if (d.spell != null)
            Text(
              d.spell!.endDate == null
                  ? '${d.plate} · ${d.spell!.spanText(kigaliToday())}'
                  : 'Drove ${d.plate} ${dayRange(d.spell!.startDate, d.spell!.endDate!)}',
              style: const TextStyle(fontSize: 13, color: Palette.ink2),
            ),
          const SizedBox(height: 10),
          Row(
            children: [
              _Figure('On time', pctText(d.onTimePct), ''),
              _Figure('Collected', pctText(d.collectionPct), ''),
              _Figure('Streak', '${d.onTimeStreak}', ''),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${d.onTime} on time · ${d.late} late · ${d.partial} partial · ${d.missed} missed · '
            'excused ${d.forgivenDays} forgiven (${rwf(d.forgivenAmount)} RWF), ${d.postponedDays} postponed',
            style: const TextStyle(fontSize: 13, color: Palette.ink2),
          ),
          const SizedBox(height: 14),
          FutureBuilder(
            future: repo.ledgerDays(d.vehicleId, from, to, assignmentId: d.assignmentId),
            builder: (context, snap) {
              final days = snap.data;
              if (days == null) return const SizedBox(height: 40);
              final cells = [for (final day in days) dayCell(day.outcome, paidLater: day.paidLater)];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final (i, day) in days.indexed) _Square(day: day.day, cell: cells[i]),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DayLegend(shown: cells.toSet()),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Text(
            grain == 'month' ? 'Month by month' : 'Week by week',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          for (final p in periods)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(periodLabel(p.start, grain)),
              subtitle: Text(
                'On time ${pctText(pctOf(p.onTime, p.settled))} · collected ${pctText(pctOf(p.collected, p.expected))} · '
                'arrears +${rwf(p.arrearsAddedAmount)} / −${rwf(p.arrearsPaidAmount)}'
                '${p.avgDaysToClear == null ? '' : ' · cleared in ${p.avgDaysToClear} days on average'}',
              ),
              trailing: Text(
                rwf(p.arrearsEndAmount),
                style: TextStyle(color: p.arrearsEndAmount > 0 ? Palette.bad : Palette.ink2),
              ),
            ),
        ],
      ),
    );
  }
}

class _Square extends StatelessWidget {
  const _Square({required this.day, required this.cell});
  final DateTime day;
  final DayCell cell;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: shortDate(day),
      child: Container(
        width: 18,
        height: 18,
        decoration: dayDecoration(cell, radius: 4),
      ),
    );
  }
}
