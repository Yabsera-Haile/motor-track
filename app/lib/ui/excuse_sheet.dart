import 'package:flutter/material.dart';

import '../data/excuses.dart';
import '../data/models.dart';
import '../data/repo.dart';
import '../format.dart';
import '../theme.dart';

/// Vehicle page → ⋮ → "Excuse days…" (owner only): one day or a range, past or
/// future, with a reason and an optional note. Excused days owe nothing.
Future<void> showExcuseSheet(BuildContext context, Repo repo, Vehicle v) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Palette.surface,
  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
  builder: (_) => _ExcuseSheet(repo: repo, vehicle: v),
);

/// What the database's answer means, for the person.
String excuseResultText(Map<String, dynamic> res, String plate) => switch (res['status']) {
  'ok' when (res['excused'] as num? ?? 0) == 0 =>
    'Nothing to excuse: those days are rest days, before the start, or already excused.',
  'ok' => [
    '${res['excused']} day${res['excused'] == 1 ? '' : 's'} excused for $plate.',
    if ((res['skipped'] as num? ?? 0) > 0)
      '${res['skipped']} skipped (rest days, before the start, or already excused).',
  ].join(' '),
  'not_owner' => 'Only the owner can excuse days.',
  'daily_only' => 'Excused days work for daily bikes only, for now.',
  'not_on_plan' => '"Postponed" is only for a bike on an ownership plan.',
  _ => 'Couldn\'t excuse those days. Check the dates and the reason.',
};

class _ExcuseSheet extends StatefulWidget {
  const _ExcuseSheet({required this.repo, required this.vehicle});
  final Repo repo;
  final Vehicle vehicle;

  @override
  State<_ExcuseSheet> createState() => _ExcuseSheetState();
}

class _ExcuseSheetState extends State<_ExcuseSheet> {
  late DateTimeRange _range = DateTimeRange(start: kigaliToday(), end: kigaliToday());
  ExcuseReason? _reason;
  ExcuseKind _kind = ExcuseKind.forgiven;
  final _note = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickRange() async {
    final today = kigaliToday();
    final first = widget.vehicle.startDate;
    final r = await showDateRangePicker(
      context: context,
      firstDate: first,
      lastDate: DateTime(today.year + 1, today.month, today.day),
      initialDateRange: _range,
      helpText: 'Days to excuse',
    );
    if (r != null) setState(() => _range = DateTimeRange(start: dateOnly(r.start), end: dateOnly(r.end)));
  }

  Future<void> _save() async {
    final reason = _reason;
    if (reason == null) {
      setState(() => _error = 'Pick a reason.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await widget.repo.excuseDays(
        widget.vehicle.id,
        from: _range.start,
        to: _range.end,
        reason: reason,
        kind: _kind,
        note: _note.text,
      );
      final text = excuseResultText(res, widget.vehicle.plate);
      if (res['status'] != 'ok') {
        setState(() => _error = text);
        return;
      }
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    } catch (_) {
      setState(() => _error = 'Couldn\'t save. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.vehicle;
    final oneDay = _range.start == _range.end;
    final days = _range.end.difference(_range.start).inDays + 1;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Excuse days · ${v.plate}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(
              'Excused days owe nothing: never late or missed, and no "not paid" alerts. '
              'Money already paid on them goes to the next days owed. You can undo it later.',
              style: TextStyle(fontSize: 14, color: Palette.ink2, height: 1.4),
            ),
            const SizedBox(height: 16),
            InkWell(
              onTap: _pickRange,
              borderRadius: BorderRadius.circular(12),
              child: InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Days',
                  suffixIcon: Icon(Icons.date_range_outlined, size: 20, color: Palette.ink2),
                ),
                child: Text(
                  oneDay
                      ? longDate(_range.start)
                      : '${shortDate(_range.start)} to ${shortDate(_range.end)} ($days days)',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text('Reason', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in ExcuseReason.values)
                  ChoiceChip(
                    label: Text(r.label),
                    selected: _reason == r,
                    onSelected: (_) => setState(() => _reason = r),
                  ),
              ],
            ),
            if (v.onOwnershipPlan) ...[
              const SizedBox(height: 16),
              const Text('Type', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              SegmentedButton<ExcuseKind>(
                segments: const [
                  ButtonSegment(value: ExcuseKind.forgiven, label: Text('Forgiven')),
                  ButtonSegment(value: ExcuseKind.postponed, label: Text('Postponed')),
                ],
                selected: {_kind},
                onSelectionChanged: (s) => setState(() => _kind = s.first),
              ),
              const SizedBox(height: 4),
              Text(
                _kind == ExcuseKind.postponed ? 'Still owed at the end of the ownership plan.' : 'Not charged at all.',
                style: const TextStyle(fontSize: 13, color: Palette.ink2),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _note,
              maxLength: 500,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _error!,
                  style: const TextStyle(color: Palette.bad, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(oneDay ? 'Excuse this day' : 'Excuse $days days'),
            ),
          ],
        ),
      ),
    );
  }
}
