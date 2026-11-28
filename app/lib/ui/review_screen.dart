import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/repo.dart';
import '../format.dart';
import '../reader/fallback_parser.dart';
import '../reader/reader_service.dart';
import '../theme.dart';
import 'inputs.dart';

/// Settings → Reader → Needs review: money-received SMS that no template could
/// read. They stay on this phone. Nothing is saved until a person checks the
/// fields, picks the bike and taps Save.
class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key, required this.repo});
  final Repo repo;

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  late Future<List<ReviewSms>> _items = ReaderService.reviewItems();

  void _reload() => setState(() => _items = ReaderService.reviewItems());

  Future<void> _dismiss(ReviewSms sms) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Not a payment from a driver?'),
        content: const Text('The message is taken off this list. Nothing is saved.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Take off list')),
        ],
      ),
    );
    if (ok != true) return;
    await ReaderService.resolveReview(sms.id);
    _reload();
  }

  Future<void> _typeIn(ReviewSms sms) async {
    final saved = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Palette.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _ReviewSheet(repo: widget.repo, sms: sms),
    );
    if (saved == null || !mounted) return;
    _reload();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(saved)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Needs review')),
    body: FutureBuilder<List<ReviewSms>>(
      future: _items,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        final items = snap.data ?? const <ReviewSms>[];
        if (items.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Nothing to review. Every M-Money message was read.', style: TextStyle(color: Palette.ink2)),
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            const Text(
              'The Reader couldn\'t read these M-Money messages, so nothing was saved for them. '
              'They are tried again whenever the Reader learns a new format.',
              style: TextStyle(fontSize: 14, color: Palette.ink2, height: 1.45),
            ),
            const SizedBox(height: 14),
            for (final sms in items) _ReviewCard(sms: sms, onTypeIn: () => _typeIn(sms), onDismiss: () => _dismiss(sms)),
          ],
        );
      },
    ),
  );
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.sms, required this.onTypeIn, required this.onDismiss});
  final ReviewSms sms;
  final VoidCallback onTypeIn;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final guess = FallbackFields.parse(sms.body);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${sms.address} · ${shortDate(toKigali(sms.date))}, ${kigaliTime(sms.date)}'
              '${sms.smsId == null ? '' : ' · SMS #${sms.smsId}'}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.ink2),
            ),
            const SizedBox(height: 8),
            SelectableText(sms.body, style: const TextStyle(fontSize: 14, height: 1.5)),
            if (guess.amount != null || guess.name != null) ...[
              const SizedBox(height: 8),
              Text(
                [
                  if (guess.amount != null) '${rwf(guess.amount!)} RWF',
                  if (guess.name != null) 'from ${guess.name}',
                  if (guess.txId == null) 'no FT Id found',
                ].join(' · '),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onDismiss, child: const Text('Not a payment')),
                const SizedBox(width: 4),
                FilledButton(onPressed: onTypeIn, child: const Text('Check and save')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Which bike an SMS is probably from: its name among the usernames, else the last 3 phone digits.
@visibleForTesting
Vehicle? guessVehicle(List<Vehicle> vehicles, String? name, String? phone) {
  String norm(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ').toUpperCase();
  if (name != null) {
    final byName = vehicles.where((v) => v.momoUsernames.any((u) => norm(u) == norm(name))).toList();
    if (byName.length == 1) return byName.single;
  }
  final last3 = digits(phone ?? '');
  if (last3.length >= 3) {
    final end = last3.substring(last3.length - 3);
    final byPhone = vehicles.where((v) => digits(v.phone).endsWith(end)).toList();
    if (byPhone.length == 1) return byPhone.single;
  }
  return null;
}

class _ReviewSheet extends StatefulWidget {
  const _ReviewSheet({required this.repo, required this.sms});
  final Repo repo;
  final ReviewSms sms;

  @override
  State<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends State<_ReviewSheet> {
  late final FallbackFields _guess = FallbackFields.parse(widget.sms.body);
  late final _amount = TextEditingController(text: _guess.amount == null ? '' : rwf(_guess.amount!));
  late final _name = TextEditingController(text: _guess.name ?? '');
  late final _txId = TextEditingController(text: _guess.txId ?? '');
  late final List<Vehicle> _bikes = widget.repo.vehicles;
  late String? _vehicleId = guessVehicle(_bikes, _guess.name, _guess.phone)?.id;

  /// Kigali wall-clock time: the SMS's own time, else when the phone got it.
  late DateTime _when = toKigali(_guess.paidAt ?? widget.sms.date);
  bool _addName = true;
  bool _saving = false;
  String? _error;

  Vehicle? get _vehicle => widget.repo.vehicleById(_vehicleId);

  bool get _nameIsNew {
    final v = _vehicle;
    final n = _name.text.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    return v != null && n.isNotEmpty && !v.momoUsernames.any((u) => u.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ') == n);
  }

  @override
  void dispose() {
    _amount.dispose();
    _name.dispose();
    _txId.dispose();
    super.dispose();
  }

  Future<void> _pickWhen() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _when,
      firstDate: DateTime(2020),
      lastDate: kigaliNow(),
    );
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_when));
    if (t == null) return;
    setState(() => _when = DateTime(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _save() async {
    final amount = int.tryParse(digits(_amount.text)) ?? 0;
    final tx = _txId.text.trim();
    final error = _vehicleId == null
        ? 'Pick the bike.'
        : amount <= 0
        ? 'Enter the amount received.'
        : tx.isEmpty
        ? 'Enter the FT Id from the message. It stops the payment counting twice.'
        : null;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await widget.repo.ingestReviewed(
        vehicleId: _vehicleId!,
        amount: amount,
        paidAt: DateTime.utc(_when.year, _when.month, _when.day, _when.hour, _when.minute).subtract(const Duration(hours: 2)),
        senderName: _name.text,
        senderPhone: _guess.phone,
        txId: tx,
        addUsername: _nameIsNew && _addName,
      );
      final done = switch (res.status) {
        'inserted' when res.possibleDuplicate =>
          'Saved for ${_vehicle?.plate}. It looks like a payment typed in by hand: see Alerts.',
        'inserted' => 'Saved for ${_vehicle?.plate}.',
        'duplicate' => 'This payment was already recorded. Taken off the list.',
        _ => null,
      };
      if (done == null) {
        setState(
          () => _error = switch (res.status) {
            'before_start' => 'This is before ${_vehicle?.plate} started. Check the date or the bike.',
            'unmatched' => 'That bike was deleted. Pick another.',
            _ => 'Couldn\'t save (${res.status}).',
          },
        );
        return;
      }
      await ReaderService.resolveReview(widget.sms.id, txId: tx);
      if (mounted) Navigator.of(context).pop(done);
    } catch (_) {
      setState(() => _error = 'Couldn\'t save. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: Palette.control, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(height: 14),
          const Text('Check and save', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          const Text(
            'The app guessed these from the message. Check each one against it.',
            style: TextStyle(fontSize: 14, color: Palette.ink2),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Palette.ground,
              border: Border.all(color: Palette.border),
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(widget.sms.body, style: const TextStyle(fontSize: 13, height: 1.45)),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            initialValue: _vehicleId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Bike'),
            items: [
              for (final v in _bikes) DropdownMenuItem(value: v.id, child: Text('${v.plate} · ${v.driverName}')),
            ],
            onChanged: (id) => setState(() => _vehicleId = id),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(9),
              ThousandsFormatter(),
            ],
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, fontFeatures: tabular),
            decoration: const InputDecoration(labelText: 'Amount', suffixText: 'RWF'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'MoMo username in the message'),
          ),
          if (_nameIsNew)
            CheckboxListTile(
              value: _addName,
              onChanged: (v) => setState(() => _addName = v ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                'Add "${_name.text.trim()}" to ${_vehicle!.plate}\'s MoMo usernames',
                style: const TextStyle(fontSize: 14),
              ),
              subtitle: const Text('So the next message from this name is read by itself.'),
            ),
          const SizedBox(height: 12),
          InkWell(
            onTap: _pickWhen,
            borderRadius: BorderRadius.circular(12),
            child: InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Date and time sent',
                suffixIcon: Icon(Icons.calendar_today_outlined, size: 20, color: Palette.ink2),
              ),
              child: Text(
                '${longDate(_when)} · ${_when.hour.toString().padLeft(2, '0')}:${_when.minute.toString().padLeft(2, '0')}',
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _txId,
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9./-]'))],
            decoration: const InputDecoration(labelText: 'FT Id (Financial Transaction Id)'),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: const TextStyle(color: Palette.bad, fontWeight: FontWeight.w600)),
            ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _saving ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Save as MoMo payment'),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
