import 'package:flutter/material.dart';

import '../data/day_payments.dart';
import '../data/repo.dart';
import '../format.dart';
import '../reader/reader_service.dart';
import '../theme.dart';
import 'report_card.dart' show SpellTag;
import 'review_screen.dart';
import 'vehicle_detail_screen.dart';

/// Home → "Collected today": every payment received on one day, newest first,
/// and what each one paid. ‹ › go to earlier days (never past today).
/// Owners and members; managers have no money card.
class DayPaymentsScreen extends StatefulWidget {
  const DayPaymentsScreen({super.key, required this.repo, this.day});
  final Repo repo;

  /// The day to open on; today when null.
  final DateTime? day;

  @override
  State<DayPaymentsScreen> createState() => _DayPaymentsScreenState();
}

class _DayPaymentsScreenState extends State<DayPaymentsScreen> {
  late DateTime _day = widget.day ?? kigaliToday();
  late Future<List<DayPayment>> _payments = widget.repo.paymentsOnDay(_day);

  /// SMS in Needs review on this phone (a Reader); null when this phone isn't one.
  int? _myReview;
  Repo get repo => widget.repo;

  @override
  void initState() {
    super.initState();
    // Live: a new payment (on any phone) reloads Repo, and then this page.
    repo.addListener(_reload);
    _loadReview();
  }

  @override
  void dispose() {
    repo.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() => _payments = repo.paymentsOnDay(_day));
    _loadReview();
  }

  Future<void> _loadReview() async {
    if (!ReaderService.supported || !(repo.myDevice?.isReader ?? false)) return;
    try {
      final s = await ReaderService.status();
      if (mounted) setState(() => _myReview = s.unreadable);
    } catch (_) {}
  }

  void _go(int days) {
    final today = kigaliToday();
    var d = DateTime(_day.year, _day.month, _day.day + days);
    if (d.isAfter(today)) d = today;
    setState(() {
      _day = d;
      _payments = repo.paymentsOnDay(d);
    });
  }

  /// The team's first day: no point going further back.
  DateTime get _firstDay {
    final starts = [for (final a in repo.assignments) a.startDate, for (final v in repo.vehicles) v.startDate];
    return starts.isEmpty ? kigaliToday() : starts.reduce((a, b) => a.isBefore(b) ? a : b);
  }

  /// The Needs review line: tappable on the Reader phone itself; elsewhere it
  /// says whose phone has them (the SMS text never leaves that phone).
  Widget? _reviewLine() {
    final mine = _myReview ?? 0;
    if (mine > 0) {
      return _Notice(
        text: needsReviewLine(mine)!,
        onTap: () async {
          await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => ReviewScreen(repo: repo)));
          _loadReview();
        },
      );
    }
    final other = repo.devices
        .where((d) => d.isReader && d.unreadableCount > 0 && d.id != repo.myDevice?.id)
        .firstOrNull;
    if (other == null) return null;
    return _Notice(text: needsReviewLine(other.unreadableCount, onPhoneOf: repo.memberName(other.memberId))!);
  }

  @override
  Widget build(BuildContext context) {
    final today = kigaliToday();
    final grace = repo.settings.grace;
    final review = _reviewLine();
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(dayPaymentsTitle(_day, today), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ),
        actions: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Day before',
            icon: const Icon(Icons.chevron_left),
            onPressed: _day.isAfter(_firstDay) ? () => _go(-1) : null,
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Day after',
            icon: const Icon(Icons.chevron_right),
            onPressed: _day.isBefore(today) ? () => _go(1) : null,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: repo.load,
        child: FutureBuilder<List<DayPayment>>(
          future: _payments,
          builder: (context, snap) {
            final children = <Widget>[
              if (review != null) ...[review, const SizedBox(height: 12)],
            ];
            if (snap.hasError) {
              children.add(
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(18),
                    child: Text("Couldn't load the payments. Pull down to try again."),
                  ),
                ),
              );
            } else if (snap.data == null) {
              children.add(
                const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              );
            } else {
              final shown = paymentsShown(snap.data!, {for (final v in repo.vehicles) v.id});
              final s = DayPaymentsSummary.of(shown, grace);
              children.add(_SummaryCard(summary: s, day: _day, today: today));
              children.add(const SizedBox(height: 12));
              if (shown.isEmpty) {
                children.add(
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        'No payments received on ${shortDate(_day)}.',
                        style: const TextStyle(color: Palette.ink2),
                      ),
                    ),
                  ),
                );
              } else {
                children.add(
                  Card(
                    child: Column(
                      children: [
                        for (final (i, p) in shown.indexed) ...[
                          if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
                          _PaymentTile(
                            payment: p,
                            repo: repo,
                            grace: grace,
                            onTap: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    VehicleDetailScreen(repo: repo, vehicleId: p.vehicleId, highlightPaymentId: p.id),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              }
            }
            return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: children);
          },
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, this.onTap});
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Palette.warnBg,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            const Icon(Icons.mark_email_unread_outlined, size: 20, color: Palette.warn),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(fontWeight: FontWeight.w600, color: Palette.ink),
              ),
            ),
            if (onTap != null) const Icon(Icons.chevron_right, color: Palette.ink2),
          ],
        ),
      ),
    ),
  );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.summary, required this.day, required this.today});
  final DayPaymentsSummary summary;
  final DateTime day;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    Widget line(String label, int amount) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Text('·  $label', style: const TextStyle(fontSize: 14, color: Palette.ink2)),
          const Spacer(),
          Text(
            rwf(amount),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, fontFeatures: tabular),
          ),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(receivedLine(s, day, today), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            if (s.count > 0) ...[
              const SizedBox(height: 4),
              line(thatDayLabel(day, today), s.forThatDay),
              line('for earlier days', s.forEarlierDays),
              line('extra / credit', s.extra),
            ],
          ],
        ),
      ),
    );
  }
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({required this.payment, required this.repo, required this.grace, required this.onTap});
  final DayPayment payment;
  final Repo repo;
  final Duration grace;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = payment;
    final plate = repo.vehicles.where((v) => v.id == p.vehicleId).firstOrNull?.plate ?? '';
    final asg = repo.assignments.where((a) => a.id == p.assignmentId).firstOrNull;
    final heading = paymentHeading(plate, asg);
    final graceDay = p.graceDay(grace);
    final (tag, tagBg, tagFg) = switch (p.source) {
      PaymentSource.momo => ('MoMo', const Color(0xFFFFF4C2), const Color(0xFF5C4A00)),
      PaymentSource.cash => ('Cash', Palette.okBg, Palette.ok),
      PaymentSource.other => ('Other', Palette.muteBg, Palette.ink2),
    };
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  kigaliTime(p.paidAt),
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: tabular),
                ),
                const SizedBox(width: 8),
                // Plate · driver, then "former" right after his name; the amount stays at the end.
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          heading.title,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (heading.former) ...[const SizedBox(width: 6), const SpellTag('former')],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  rwf(p.amount),
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, fontFeatures: tabular),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(p.paidText(grace), style: const TextStyle(fontSize: 13, color: Palette.ink)),
            if (graceDay != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'for ${shortDate(graceDay)} · before its Day missed time',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.warn),
                ),
              ),
            const SizedBox(height: 4),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: tagBg, borderRadius: BorderRadius.circular(6)),
                  child: Text(
                    tag,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tagFg),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    [
                      'held by ${repo.memberName(p.heldById)}',
                      if (p.source == PaymentSource.momo && p.txId != null) 'FT ${p.txId}',
                    ].join(' · '),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Palette.ink2),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
