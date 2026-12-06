// Owner actions on drivers (0.11.0): change a bike's driver, edit a driver,
// "No driver from…", write off days of an ended time on a bike, and the
// check that warns when a "new" driver is someone already known.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/models.dart';
import '../data/phone.dart';
import '../data/repo.dart';
import '../format.dart';
import '../theme.dart';
import 'inputs.dart';

void _snack(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

/// What to do when a new driver's phone, MoMo name or name is already known.
sealed class DriverChoice {
  const DriverChoice();
}

class UseKnownDriver extends DriverChoice {
  const UseKnownDriver(this.id, this.name);
  final String id;
  final String name;
}

class AddNewDriver extends DriverChoice {
  const AddNewDriver();
}

/// Looks up drivers with the same phone, MoMo name or name. None: [AddNewDriver].
/// Some: asks whether it's one of them. Null: the person went back.
Future<DriverChoice?> checkKnownDriver(
  BuildContext context,
  Repo repo, {
  required String name,
  required String phone,
  required List<String> usernames,
}) async {
  List<DriverMatch> matches;
  try {
    matches = await repo.driverMatches(phone: phone, usernames: usernames, name: name);
  } catch (_) {
    if (context.mounted) _snack(context, 'Couldn\'t check for known drivers. Check your connection.');
    return null;
  }
  if (matches.isEmpty || !context.mounted) return const AddNewDriver();
  return showDialog<DriverChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Is this a driver you already know?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'These drivers have the same phone number, MoMo name or name. Pick one so the same '
              'person isn\'t added twice: what he owes stays with him.',
              style: TextStyle(color: Palette.ink2, height: 1.4),
            ),
            const SizedBox(height: 12),
            for (final m in matches)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  title: Text(m.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text([m.where, if (m.daysOwed > 0) 'owes ${daysWord(m.daysOwed)}', m.why].join(' · ')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).pop(UseKnownDriver(m.id, m.name)),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Back')),
        TextButton(
          onPressed: () => Navigator.of(context).pop(const AddNewDriver()),
          child: const Text('No, add a new driver'),
        ),
      ],
    ),
  );
}

/// "1 day", "3 days"
String daysWord(int n) => '$n day${n == 1 ? '' : 's'}';

/// MoMo names as chips with an Add field.
class UsernamesField extends StatefulWidget {
  const UsernamesField({super.key, required this.names, required this.onChanged, this.error});
  final List<String> names;
  final ValueChanged<List<String>> onChanged;
  final String? error;

  @override
  State<UsernamesField> createState() => UsernamesFieldState();
}

class UsernamesFieldState extends State<UsernamesField> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// Adds what's typed (also called before saving).
  void commit() {
    final n = _text.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (n.isEmpty) return;
    if (!widget.names.any((u) => u.toUpperCase() == n.toUpperCase())) widget.onChanged([...widget.names, n]);
    _text.clear();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.names.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final u in widget.names)
              InputChip(
                label: Text(u, style: const TextStyle(fontWeight: FontWeight.w600)),
                backgroundColor: Palette.muteBg,
                side: BorderSide.none,
                deleteButtonTooltipMessage: 'Remove $u',
                onDeleted: () => widget.onChanged([...widget.names]..remove(u)),
              ),
          ],
        ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: _text,
              onSubmitted: (_) => commit(),
              decoration: InputDecoration(
                hintText: widget.names.isEmpty ? 'MoMo name, e.g. Xxx MUGABO' : 'Add another MoMo name',
                errorText: widget.error,
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(onPressed: commit, child: const Text('Add')),
        ],
      ),
    ],
  );
}

/// The top of a bottom sheet: title, close.
class _SheetHeader extends StatelessWidget {
  const _SheetHeader(this.title, {this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            if (subtitle != null) Text(subtitle!, style: const TextStyle(color: Palette.ink2)),
          ],
        ),
      ),
      IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).pop()),
    ],
  );
}

Future<T?> _sheet<T>(BuildContext context, Widget child) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(20, 12, 20, 24), child: child),
  ),
);

Future<DateTime?> _pickDay(BuildContext context, DateTime initial, {DateTime? first, DateTime? last}) {
  final f = first ?? DateTime(2024);
  final l = last ?? kigaliToday().add(const Duration(days: 31));
  final i = initial.isBefore(f) ? f : (initial.isAfter(l) ? l : initial);
  return showDatePicker(context: context, initialDate: i, firstDate: f, lastDate: l);
}

// ---------------------------------------------------------------------------
// Change driver
// ---------------------------------------------------------------------------

/// Owners: a new driver for [vehicle] from a chosen day. True when changed.
Future<bool> showChangeDriverSheet(BuildContext context, Repo repo, Vehicle vehicle) async =>
    await _sheet<bool>(context, _ChangeDriverSheet(repo: repo, vehicle: vehicle)) ?? false;

class _ChangeDriverSheet extends StatefulWidget {
  const _ChangeDriverSheet({required this.repo, required this.vehicle});
  final Repo repo;
  final Vehicle vehicle;

  @override
  State<_ChangeDriverSheet> createState() => _ChangeDriverSheetState();
}

class _ChangeDriverSheetState extends State<_ChangeDriverSheet> {
  final _form = GlobalKey<FormState>();
  final _names = GlobalKey<UsernamesFieldState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  late final _amount = TextEditingController(text: rwf(widget.vehicle.amount));
  List<String> _usernames = [];
  String? _usernameError;
  late DateTime _start = kigaliToday();

  /// A driver already known, picked from the list or from the warning.
  Driver? _known;
  bool _saving = false;

  Assignment? get _current => widget.repo.currentAssignment(widget.vehicle.id);

  @override
  void dispose() {
    for (final c in [_name, _phone, _amount]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickKnown() async {
    final d = await showDriverPicker(context, widget.repo, title: 'Pick a driver', exclude: {?_current?.driverId});
    if (d != null) setState(() => _known = d);
  }

  Future<void> _save() async {
    _names.currentState?.commit();
    String? driverId = _known?.id;
    if (driverId == null) {
      final ok = _form.currentState!.validate();
      setState(() => _usernameError = _usernames.isEmpty ? 'Add the MoMo name he pays from.' : null);
      if (!ok || _usernames.isEmpty) return;
      final phone = normalizePhone(_phone.text) ?? _phone.text.trim();
      final choice = await checkKnownDriver(
        context,
        widget.repo,
        name: _name.text.trim(),
        phone: phone,
        usernames: _usernames,
      );
      if (choice == null || !mounted) return;
      if (choice case UseKnownDriver(:final id)) {
        driverId = id;
        setState(() => _known = widget.repo.driver(id));
      }
    }
    final amount = int.tryParse(digits(_amount.text));
    if (amount == null || amount <= 0) {
      _snack(context, 'Enter the amount.');
      return;
    }
    setState(() => _saving = true);
    try {
      final res = await widget.repo.changeDriver(
        widget.vehicle.id,
        start: _start,
        driverId: driverId,
        name: driverId == null ? _name.text.trim() : null,
        phone: driverId == null ? (normalizePhone(_phone.text) ?? _phone.text.trim()) : null,
        usernames: driverId == null ? _usernames : null,
        amount: amount,
      );
      if (!mounted) return;
      final msg = switch (res['status']) {
        'ok' => null,
        'not_owner' => 'Only an owner can change a driver.',
        'too_early' =>
          'Pick ${res['earliest'] == null ? 'a later day' : shortDate(parseDate(res['earliest'] as String))} or later: '
              'the driver before already has those days.',
        'same_driver' => 'He already drives this bike.',
        'driver_busy' =>
          'He drives ${res['plate'] ?? 'another bike'} from after that day. Change the driver there first.',
        'overlap' => 'Those days already belong to another driver.',
        'invalid' => 'Check the day and the name.',
        _ => 'Couldn\'t change the driver (${res['status']}).',
      };
      if (msg != null) {
        _snack(context, msg);
        return;
      }
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) _snack(context, 'Couldn\'t save. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final known = _known;
    final endsOn = _start.subtract(const Duration(days: 1));
    final movesFrom = known?.currentPlate;
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SheetHeader('Change driver', subtitle: widget.vehicle.plate),
          const SizedBox(height: 12),
          InkWell(
            onTap: () async {
              final d = await _pickDay(context, _start, first: current?.startDate.add(const Duration(days: 1)));
              if (d != null) setState(() => _start = d);
            },
            child: InputDecorator(
              decoration: const InputDecoration(labelText: 'New driver\'s first day'),
              child: Text(longDate(_start), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            current == null
                ? 'The bike has no driver now. Days before this owe nothing.'
                : '${current.driverName}\'s last day is ${shortDate(endsOn)}. What he owes stays with him.',
            style: const TextStyle(fontSize: 13, color: Palette.ink2),
          ),
          const SizedBox(height: 16),
          if (known != null)
            Card(
              child: ListTile(
                title: Text(known.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(
                  [
                    if (known.phone.isNotEmpty) displayPhone(known.phone),
                    if (movesFrom != null) 'moves from $movesFrom (ends ${shortDate(endsOn)})',
                    if (known.daysOwed > 0) 'owes ${daysWord(known.daysOwed)}',
                  ].join(' · '),
                ),
                trailing: IconButton(
                  tooltip: 'Someone else',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _known = null),
                ),
              ),
            )
          else ...[
            TextFormField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Driver name'),
              validator: (s) => (s ?? '').trim().isEmpty ? 'Enter the driver\'s name.' : null,
            ),
            TextFormField(
              controller: _phone,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Phone number'),
              validator: (s) => normalizePhone(s ?? '') == null ? 'Enter a full phone number.' : null,
            ),
            const SizedBox(height: 8),
            UsernamesField(
              key: _names,
              names: _usernames,
              error: _usernameError,
              onChanged: (n) => setState(() => _usernames = n),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _pickKnown,
                icon: const Icon(Icons.person_search_outlined),
                label: const Text('Pick a driver already known'),
              ),
            ),
          ],
          const SizedBox(height: 8),
          TextFormField(
            controller: _amount,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, ThousandsFormatter()],
            decoration: InputDecoration(
              labelText: switch (widget.vehicle.frequency) {
                Frequency.daily => 'Amount per day',
                Frequency.weekly => 'Amount per week',
                Frequency.monthly => 'Amount per month',
              },
              suffixText: 'RWF',
              helperText: 'Other terms stay as the bike\'s: ${widget.vehicle.terms}',
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            child: Text(_saving ? 'Saving…' : 'Change driver'),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Pick a known driver
// ---------------------------------------------------------------------------

/// A searchable list of known drivers. Null: none picked.
Future<Driver?> showDriverPicker(
  BuildContext context,
  Repo repo, {
  required String title,
  Set<String> exclude = const {},
  bool Function(Driver d)? only,
}) => _sheet<Driver>(context, _DriverPicker(repo: repo, title: title, exclude: exclude, only: only));

class _DriverPicker extends StatefulWidget {
  const _DriverPicker({required this.repo, required this.title, required this.exclude, this.only});
  final Repo repo;
  final String title;
  final Set<String> exclude;
  final bool Function(Driver d)? only;

  @override
  State<_DriverPicker> createState() => _DriverPickerState();
}

class _DriverPickerState extends State<_DriverPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final list = [
      for (final d in widget.repo.drivers)
        if (!widget.exclude.contains(d.id) &&
            (widget.only?.call(d) ?? true) &&
            (q.isEmpty ||
                d.name.toLowerCase().contains(q) ||
                d.momoUsernames.any((u) => u.toLowerCase().contains(q)) ||
                (digits(q).length >= 3 && digits(d.phone).contains(digits(q)))))
          d,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SheetHeader(widget.title),
        TextField(
          autofocus: false,
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Name, MoMo name or phone'),
          onChanged: (s) => setState(() => _q = s),
        ),
        const SizedBox(height: 8),
        if (list.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'No driver found.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Palette.ink2),
            ),
          ),
        for (final d in list)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(d.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(driverLine(d)),
            onTap: () => Navigator.of(context).pop(d),
          ),
      ],
    );
  }
}

/// "Drives RD 101 A · owes 2 days", "Drove RD 202 B until 29 Nov · owes 1 day"
String driverLine(Driver d, {bool amounts = false}) => [
  if (d.currentPlate != null)
    'Drives ${d.currentPlate}'
  else if (d.lastPlate != null)
    'Drove ${d.lastPlate}${d.lastEndDate == null ? '' : ' until ${shortDate(d.lastEndDate!)}'}'
  else
    'No bike',
  if (d.daysOwed > 0) 'owes ${daysWord(d.daysOwed)}${amounts ? ' (${rwf(d.owed)} RWF)' : ''}',
  if (amounts && d.credit > 0) '${rwf(d.credit)} RWF overpaid',
].join(' · ');

// ---------------------------------------------------------------------------
// Edit driver
// ---------------------------------------------------------------------------

/// Owners: a driver's name, phone and MoMo names. True when saved.
Future<bool> showEditDriverSheet(BuildContext context, Repo repo, Driver driver) async =>
    await _sheet<bool>(context, _EditDriverSheet(repo: repo, driver: driver)) ?? false;

class _EditDriverSheet extends StatefulWidget {
  const _EditDriverSheet({required this.repo, required this.driver});
  final Repo repo;
  final Driver driver;

  @override
  State<_EditDriverSheet> createState() => _EditDriverSheetState();
}

class _EditDriverSheetState extends State<_EditDriverSheet> {
  final _form = GlobalKey<FormState>();
  final _names = GlobalKey<UsernamesFieldState>();
  late final _name = TextEditingController(text: widget.driver.name);
  late final _phone = TextEditingController(text: displayPhone(widget.driver.phone));
  late List<String> _usernames = [...widget.driver.momoUsernames];
  String? _usernameError;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    _names.currentState?.commit();
    final ok = _form.currentState!.validate();
    setState(() => _usernameError = _usernames.isEmpty ? 'Add the MoMo name he pays from.' : null);
    if (!ok || _usernames.isEmpty) return;
    final phone = normalizePhone(_phone.text) ?? _phone.text.trim();
    // A phone or MoMo name that another driver already has: say so before saving.
    final others = [
      for (final m
          in await widget.repo
              .driverMatches(phone: phone, usernames: _usernames)
              .catchError((Object _) => <DriverMatch>[]))
        if (m.id != widget.driver.id && (m.samePhone || m.sameNames.isNotEmpty)) m,
    ];
    if (!mounted) return;
    if (others.isNotEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Another driver has this'),
          content: Text(
            [for (final m in others) '${m.name}: ${m.why}'].join('\n'),
            style: const TextStyle(height: 1.4),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Back')),
            TextButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Save anyway')),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      final status = await widget.repo.updateDriver(
        widget.driver.id,
        name: _name.text.trim(),
        phone: phone,
        usernames: _usernames,
      );
      if (!mounted) return;
      if (status == 'ok') {
        Navigator.of(context).pop(true);
      } else {
        _snack(context, status == 'not_owner' ? 'Only an owner can edit a driver.' : 'Couldn\'t save ($status).');
      }
    } catch (_) {
      if (mounted) _snack(context, 'Couldn\'t save. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Form(
    key: _form,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SheetHeader('Edit driver'),
        TextFormField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Driver name'),
          validator: (s) => (s ?? '').trim().isEmpty ? 'Enter the driver\'s name.' : null,
        ),
        TextFormField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone number'),
          validator: (s) => normalizePhone(s ?? '') == null ? 'Enter a full phone number.' : null,
        ),
        const SizedBox(height: 12),
        const Text('MoMo names', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        UsernamesField(
          key: _names,
          names: _usernames,
          error: _usernameError,
          onChanged: (n) => setState(() => _usernames = n),
        ),
        const SizedBox(height: 6),
        const Text(
          'Exactly as in the M-Money SMS. Every change is written in the log.',
          style: TextStyle(fontSize: 13, color: Palette.ink2),
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _saving ? null : _save,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          child: Text(_saving ? 'Saving…' : 'Save'),
        ),
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// No driver from…
// ---------------------------------------------------------------------------

/// Owners: the bike's current driver stops after a chosen day. True when done.
Future<bool> confirmEndAssignment(BuildContext context, Repo repo, Vehicle vehicle) async {
  final a = repo.currentAssignment(vehicle.id);
  if (a == null) return false;
  final today = kigaliToday();
  final last = await _pickDay(context, today.isBefore(a.startDate) ? a.startDate : today, first: a.startDate);
  if (last == null || !context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('${a.driverName} stops on ${shortDate(last)}?'),
      content: Text(
        '${vehicle.plate} has no driver after ${longDate(last)}: no payments are expected for it. '
        'What ${a.driverName} owes stays with him.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('No driver')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    final status = await repo.endAssignment(vehicle.id, last);
    if (status == 'ok') return true;
    if (context.mounted) {
      _snack(context, status == 'not_owner' ? 'Only an owner can do this.' : 'Couldn\'t save ($status).');
    }
  } catch (_) {
    if (context.mounted) _snack(context, 'Couldn\'t save. Check your connection and try again.');
  }
  return false;
}

// ---------------------------------------------------------------------------
// Write off
// ---------------------------------------------------------------------------

/// Owners: write off chosen unpaid days of an ended assignment. True when done.
Future<bool> showWriteOffSheet(BuildContext context, Repo repo, Assignment a) async =>
    await _sheet<bool>(context, _WriteOffSheet(repo: repo, assignment: a)) ?? false;

class _WriteOffSheet extends StatefulWidget {
  const _WriteOffSheet({required this.repo, required this.assignment});
  final Repo repo;
  final Assignment assignment;

  @override
  State<_WriteOffSheet> createState() => _WriteOffSheetState();
}

class _WriteOffSheetState extends State<_WriteOffSheet> {
  late final Future<List<DueRow>> _days = widget.repo.unpaidDays(widget.assignment.id).then((d) {
    _ticked = {for (final x in d) x.dueDate};
    return d;
  });
  Set<DateTime> _ticked = {};
  final _reason = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save(List<DueRow> days) async {
    if (_ticked.isEmpty) return _snack(context, 'Tick at least one day.');
    if (_reason.text.trim().isEmpty) return _snack(context, 'Say why, for the log.');
    setState(() => _saving = true);
    try {
      final res = await widget.repo.writeOffDays(widget.assignment.id, _ticked.toList()..sort(), _reason.text);
      if (!mounted) return;
      if (res['status'] == 'ok') {
        Navigator.of(context).pop(true);
        return;
      }
      _snack(context, switch (res['status']) {
        'not_owner' => 'Only an owner can write off days.',
        'not_ended' => 'Only days of a driver who left the bike can be written off.',
        'nothing_owed' => 'Those days are already paid.',
        _ => 'Couldn\'t save (${res['status']}).',
      });
    } catch (_) {
      if (mounted) _snack(context, 'Couldn\'t save. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<DueRow>>(
    future: _days,
    builder: (context, snap) {
      final a = widget.assignment;
      final header = _SheetHeader('Write off days', subtitle: '${a.driverName} · ${a.plate} · ${a.dates}');
      if (snap.hasError) return Column(children: [header, const Text('Couldn\'t load the days.')]);
      if (!snap.hasData) {
        return Column(
          children: [
            header,
            const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()),
          ],
        );
      }
      final days = snap.data!;
      final total = days.where((d) => _ticked.contains(d.dueDate)).fold(0, (s, d) => s + d.remaining);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (days.isEmpty)
            const Padding(padding: EdgeInsets.all(16), child: Text('He owes nothing here.'))
          else ...[
            const Text(
              'Ticked days owe nothing more. They show as written off, and you can undo it.',
              style: TextStyle(color: Palette.ink2),
            ),
            for (final d in days)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _ticked.contains(d.dueDate),
                onChanged: (on) => setState(() => on == true ? _ticked.add(d.dueDate) : _ticked.remove(d.dueDate)),
                title: Text(headerDate(d.dueDate)),
                subtitle: Text('${rwf(d.remaining)} RWF unpaid'),
              ),
            TextField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Why', hintText: 'e.g. Sick, left the job'),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _saving ? null : () => _save(days),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              child: Text(_saving ? 'Saving…' : 'Write off ${daysWord(_ticked.length)} · ${rwf(total)} RWF'),
            ),
          ],
        ],
      );
    },
  );
}
