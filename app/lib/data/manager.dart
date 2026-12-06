// What a manager sees: bikes, statuses, days and percentages. No amounts:
// the database's manager_* functions never return one, and nothing here
// makes one up.
import '../format.dart';
import 'card_state.dart';
import 'excuses.dart';
import 'models.dart';
import 'spells.dart';

/// One day, as the manager_* functions return it.
class ManagerDay {
  const ManagerDay({required this.date, required this.status, this.excuseReason, this.excuseKind, this.paidLaterAt});
  final DateTime date;
  final DueStatus status;

  /// A missed day paid in full later: when (a time, never an amount).
  final DateTime? paidLaterAt;
  final ExcuseReason? excuseReason;
  final ExcuseKind? excuseKind;

  factory ManagerDay.fromJson(Map<String, dynamic> j) => ManagerDay(
    date: parseDate((j['date'] ?? j['due_date']) as String),
    status: dueStatusFromDb(j['status'] as String? ?? 'rest'),
    excuseReason: j['excuse_reason'] == null ? null : ExcuseReason.fromDb(j['excuse_reason'] as String),
    excuseKind: j['excuse_reason'] == null ? null : ExcuseKind.fromDb(j['excuse_kind'] as String?),
    paidLaterAt: j['paid_later_at'] == null ? null : DateTime.parse(j['paid_later_at'] as String),
  );

  DayCell get cell => dayCell(status, paidLater: paidLaterAt != null);

  bool get partlyPaid => status == DueStatus.partial || status == DueStatus.partialOpen;

  /// Still before its Day missed time (late, not arrears).
  bool get stillOpen => status == DueStatus.open || status == DueStatus.partialOpen;
}

/// A bike on the manager's Home (manager_bikes()).
class ManagerBike {
  const ManagerBike({
    required this.id,
    required this.plate,
    required this.driverName,
    required this.phone,
    required this.isActive,
    required this.startDate,
    required this.today,
    required this.owed,
    required this.last7,
    this.frequency = Frequency.daily,
    this.driverId,
    this.drivers = const [],
  });

  /// The driver now. Null: the bike has no driver.
  final String? driverId;

  /// Everyone who drove it, newest first, with how many days each still owes.
  final List<ManagerDriverSpell> drivers;

  bool get hasDriver => driverId != null || (drivers.isEmpty && driverName.isNotEmpty);

  final String id;
  final String plate;
  final String driverName;
  final String phone;
  final bool isActive;
  final DateTime startDate;
  final Frequency frequency;

  /// Today's due (null: nothing due today).
  final ManagerDay? today;

  /// Earlier days not fully paid, oldest first.
  final List<ManagerDay> owed;
  final List<ManagerDay> last7;

  factory ManagerBike.fromJson(Map<String, dynamic> j) => ManagerBike(
    id: j['id'] as String,
    plate: j['plate'] as String,
    driverName: j['driver_name'] as String,
    phone: j['phone'] as String? ?? '',
    isActive: j['is_active'] as bool? ?? true,
    startDate: parseDate(j['start_date'] as String),
    frequency: Frequency.values.byName(j['frequency'] as String? ?? 'daily'),
    today: j['today'] == null ? null : ManagerDay.fromJson((j['today'] as Map).cast<String, dynamic>()),
    owed: [for (final d in (j['owed'] as List? ?? const [])) ManagerDay.fromJson((d as Map).cast<String, dynamic>())],
    last7: [for (final d in (j['last7'] as List? ?? const [])) ManagerDay.fromJson((d as Map).cast<String, dynamic>())],
    driverId: j['driver_id'] as String?,
    drivers: [
      for (final d in (j['drivers'] as List? ?? const []))
        ManagerDriverSpell.fromJson((d as Map).cast<String, dynamic>()),
    ],
  );

  /// As a Vehicle, for the shared Call button and SMS link (the rent is not known here: 0).
  Vehicle get asVehicle => Vehicle(
    id: id,
    driverName: driverName,
    plate: plate,
    phone: phone,
    momoUsernames: const [],
    amount: 0,
    frequency: frequency,
    firstDueDate: null,
    restWeekdays: const [],
    startDate: startDate,
    isActive: isActive,
  );
}

/// One driver's time on a bike, for managers: no amounts, only days owed.
class ManagerDriverSpell {
  const ManagerDriverSpell({
    required this.driverId,
    required this.name,
    required this.startDate,
    this.endDate,
    this.daysOwed = 0,
  });

  final String driverId;
  final String name;
  final DateTime startDate;
  final DateTime? endDate;
  final int daysOwed;

  /// "27 Oct – 29 Nov", "From 7 Dec"
  String get dates =>
      endDate == null ? 'From ${shortDate(startDate)}' : '${shortDate(startDate)} – ${shortDate(endDate!)}';

  factory ManagerDriverSpell.fromJson(Map<String, dynamic> j) => ManagerDriverSpell(
    driverId: j['driver_id'] as String,
    name: j['name'] as String? ?? '',
    startDate: parseDate(j['start_date'] as String),
    endDate: j['end_date'] == null ? null : parseDate(j['end_date'] as String),
    daysOwed: (j['days_owed'] as num?)?.toInt() ?? 0,
  );
}

/// A driver with no bike now (manager_former_drivers()): days owed, never amounts.
class ManagerFormerDriver {
  const ManagerFormerDriver({
    required this.driverId,
    required this.name,
    this.phone = '',
    this.lastPlate,
    this.lastEndDate,
    this.daysOwed = 0,
  });

  final String driverId;
  final String name;
  final String phone;
  final String? lastPlate;
  final DateTime? lastEndDate;
  final int daysOwed;

  factory ManagerFormerDriver.fromJson(Map<String, dynamic> j) => ManagerFormerDriver(
    driverId: j['driver_id'] as String,
    name: j['name'] as String? ?? '',
    phone: j['phone'] as String? ?? '',
    lastPlate: j['last_plate'] as String?,
    lastEndDate: j['last_end_date'] == null ? null : parseDate(j['last_end_date'] as String),
    daysOwed: (j['days_owed'] as num?)?.toInt() ?? 0,
  );
}

/// "owes 1 day", "owes 3 days", "owes nothing"
String owesDays(int n) => n == 0 ? 'owes nothing' : 'owes $n day${n == 1 ? '' : 's'}';

/// "Mon" for a day in the last week, else "Mon 16 Nov".
String dayWord(DateTime day, DateTime today) {
  final ago = today.difference(day).inDays;
  return ago >= 0 && ago < 7 ? weekdayShort[day.weekday - 1] : shortDate(day);
}

/// "Mon", "Mon and Tue", "Mon, Tue and Wed".
String dayList(List<DateTime> days, DateTime today) {
  final w = [for (final d in days) dayWord(d, today)];
  if (w.length <= 1) return w.join();
  return '${w.sublist(0, w.length - 1).join(', ')} and ${w.last}';
}

/// What is still owed, in days: "Owes 1 day (Mon)", "Owes 2 days (Mon, Tue)",
/// "Owes part of Mon", "Owes 1 day (Mon) and part of Tue". Null: nothing owed.
String? owedText(List<ManagerDay> owed, DateTime today) {
  if (owed.isEmpty) return null;
  final full = [
    for (final d in owed)
      if (!d.partlyPaid) d.date,
  ];
  final part = [
    for (final d in owed)
      if (d.partlyPaid) d.date,
  ];
  final words = <String>[
    if (full.isNotEmpty)
      'Owes ${full.length} day${full.length == 1 ? '' : 's'} (${[for (final d in full) dayWord(d, today)].join(', ')})',
    if (part.isNotEmpty) '${full.isEmpty ? 'Owes part' : 'part'} of ${dayList(part, today)}',
  ];
  return words.join(' and ');
}

/// The manager's card: like the team's, with days instead of amounts.
/// [cutoff] is the Day missed time ("14:00"); [now] Kigali wall-clock.
CardState describeManagerCard(
  ManagerBike b, {
  required String deadline,
  required DateTime today,
  required DateTime now,
  Duration grace = const Duration(hours: 7),
}) {
  if (!b.isActive) {
    return const CardState(CardKind.inactive, 'Inactive', '', 'Switched off', Tone.mute, Tone.mute);
  }
  final nowAt = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute, now.second);
  final cutoff = DateTime.utc(today.year, today.month, today.day).add(grace);
  final cutoffLabel = '${cutoff.hour.toString().padLeft(2, '0')}:${cutoff.minute.toString().padLeft(2, '0')}';
  // Only yesterday is owed, and its Day missed time hasn't come: late, not arrears (amber).
  final inGrace = b.owed.isNotEmpty && b.owed.every((d) => d.stillOpen) && nowAt.isBefore(cutoff);
  final owes = owedText(b.owed, today);
  final owesNote = owes == null ? null : (inGrace ? '$owes · due by $cutoffLabel (late)' : owes);
  final owesTone = inGrace ? Tone.warn : Tone.bad;

  final t = b.today;
  if (t == null) {
    return owesNote == null
        ? const CardState(CardKind.nothingDue, 'Nothing due', '', 'Nothing owed', Tone.mute, Tone.mute)
        : CardState(CardKind.unpaid, 'Owes', '', owesNote, owesTone, owesTone);
  }
  final [h, m] = deadline.split(':').map(int.parse).toList();
  final afterDeadline = !nowAt.isBefore(DateTime.utc(t.date.year, t.date.month, t.date.day, h, m));
  CardState s(CardKind k, String label, String fallbackNote, Tone tone) =>
      CardState(k, label, '', owesNote ?? fallbackNote, tone, owesNote == null ? Tone.mute : owesTone);
  return switch (t.status) {
    DueStatus.onTime ||
    DueStatus.late => s(CardKind.paid, 'Paid', 'Nothing owed', owesNote == null ? Tone.ok : owesTone),
    DueStatus.partialOpen ||
    DueStatus.partial => s(CardKind.partial, 'Partial', 'Part of today still to pay', Tone.warn),
    DueStatus.rest => s(CardKind.rest, 'Rest day', 'No payment expected', owesNote == null ? Tone.mute : owesTone),
    DueStatus.excused => s(
      CardKind.excused,
      'Excused · ${(t.excuseReason ?? ExcuseReason.other).label}',
      'Nothing owed today',
      Tone.mute,
    ),
    _ => s(
      CardKind.unpaid,
      'Not paid yet',
      afterDeadline ? 'Not paid by $deadline' : 'Due by $deadline',
      afterDeadline || (owesNote != null && !inGrace) ? Tone.bad : (owesNote != null ? Tone.warn : Tone.mute),
    ),
  };
}

/// The 7-day strip.
List<DayCell> managerLastSeven(List<ManagerDay> days, DateTime today) {
  final byDate = {for (final d in days) d.date: d};
  return List.generate(7, (i) {
    final day = today.subtract(Duration(days: 6 - i));
    final s = byDate[DateTime(day.year, day.month, day.day)];
    return s == null ? DayCell.none : s.cell;
  });
}

DayCell cellForManagerStatus(DueStatus s) => dayCell(s);

/// Percentages of one driver's days (or a whole bike's) in a report.
class ManagerRates {
  const ManagerRates({this.onTimePct, this.latePct, this.partialPct, this.missedPct, this.collectionPct});
  final int? onTimePct;
  final int? latePct;
  final int? partialPct;
  final int? missedPct;
  final int? collectionPct;

  factory ManagerRates.fromJson(Map<String, dynamic> j) => ManagerRates(
    onTimePct: (j['on_time_pct'] as num?)?.toInt(),
    latePct: (j['late_pct'] as num?)?.toInt(),
    partialPct: (j['partial_pct'] as num?)?.toInt(),
    missedPct: (j['missed_pct'] as num?)?.toInt(),
    collectionPct: (j['collection_pct'] as num?)?.toInt(),
  );
}

/// One driver of a bike in the report's period, with his own percentages.
class ManagerReportDriver {
  const ManagerReportDriver({
    required this.spell,
    this.rates = const ManagerRates(),
    this.days = 0,
    this.paybackOnly = false,
  });
  final ReportSpell spell;
  final ManagerRates rates;

  /// His days due in the period.
  final int days;

  /// No days in the period: listed because he paid money in it for earlier days.
  final bool paybackOnly;

  factory ManagerReportDriver.fromJson(Map<String, dynamic> j) => ManagerReportDriver(
    spell: ReportSpell.fromJson(j),
    rates: ManagerRates.fromJson(j),
    days: (j['days'] as num?)?.toInt() ?? 0,
    paybackOnly: j['payback_only'] as bool? ?? false,
  );
}

/// One week of a bike's bar chart: the bike's rate, and each driver's share
/// of it (newest driver first), so the parts stack up to the bar.
class ManagerWeek {
  const ManagerWeek(this.week, this.collectionPct, [this.parts = const []]);

  /// Its Monday.
  final DateTime week;

  /// Null: nothing was due that week (no driver, or rest days only).
  final int? collectionPct;
  final List<(String, int)> parts;

  bool get idle => collectionPct == null;
}

/// A row of the manager's report (manager_report()): percentages only.
class ManagerReportRow {
  const ManagerReportRow({
    required this.vehicleId,
    required this.plate,
    required this.driverName,
    required this.isActive,
    this.currentDriverName,
    this.onTimePct,
    this.latePct,
    this.missedPct,
    this.collectionPct,
    this.weekly = const [],
    this.drivers = const [],
  });

  final String vehicleId;
  final String plate;

  /// The period's only driver, else the current one (what older apps showed).
  final String driverName;

  /// Who drives it now; null: nobody.
  final String? currentDriverName;
  final bool isActive;

  /// The whole bike. Shown only when one driver drove it in the period: rates
  /// are never mixed across drivers.
  final int? onTimePct;
  final int? latePct;
  final int? missedPct;
  final int? collectionPct;
  final List<ManagerWeek> weekly;

  /// Each driver in the period, newest first.
  final List<ManagerReportDriver> drivers;

  /// The period's drivers, and former drivers listed only for the days they still owe.
  List<ManagerReportDriver> get mainDrivers => [
    for (final d in drivers)
      if (!d.spell.owesOnly) d,
  ];
  List<ManagerReportDriver> get owing => [
    for (final d in drivers)
      if (d.spell.owesOnly) d,
  ];

  /// No driver rows: an older server (its label as before), or nobody drove it.
  SpellHeader get header => drivers.isEmpty
      ? SpellHeader(
          title: driverName.isEmpty ? plate : '$plate · $driverName',
          line: driverName.isEmpty ? 'No driver now' : null,
        )
      : SpellHeader.of(plate, [for (final d in drivers) d.spell], currentDriverName);

  /// The rates to show at the top: the single driver's own, or the bike's.
  ManagerRates get topRates => mainDrivers.length == 1
      ? mainDrivers.single.rates
      : ManagerRates(onTimePct: onTimePct, latePct: latePct, missedPct: missedPct, collectionPct: collectionPct);

  factory ManagerReportRow.fromJson(Map<String, dynamic> j) => ManagerReportRow(
    vehicleId: j['vehicle_id'] as String,
    plate: j['plate'] as String,
    driverName: j['driver_name'] as String,
    currentDriverName: j['current_driver_name'] as String?,
    isActive: j['is_active'] as bool? ?? true,
    onTimePct: (j['on_time_pct'] as num?)?.toInt(),
    latePct: (j['late_pct'] as num?)?.toInt(),
    missedPct: (j['missed_pct'] as num?)?.toInt(),
    collectionPct: (j['collection_pct'] as num?)?.toInt(),
    weekly: [
      for (final w in (j['weekly'] as List? ?? const []))
        ManagerWeek(parseDate((w as Map)['week'] as String), (w['collection_pct'] as num?)?.toInt(), [
          for (final p in (w['parts'] as List? ?? const []))
            ((p as Map)['assignment_id'] as String, (p['collection_pct'] as num?)?.toInt() ?? 0),
        ]),
    ],
    drivers: [for (final d in (j['drivers'] as List? ?? const [])) ManagerReportDriver.fromJson((d as Map).cast())],
  );
}

/// An alert as a manager sees it (manager_alerts()).
class ManagerAlert {
  const ManagerAlert({
    required this.id,
    required this.type,
    required this.vehicleId,
    required this.title,
    required this.body,
    required this.createdAt,
    this.resolvedAt,
  });

  final String id;
  final String type;
  final String? vehicleId;
  final String title;
  final String body;
  final DateTime createdAt;
  final DateTime? resolvedAt;

  factory ManagerAlert.fromJson(Map<String, dynamic> j) => ManagerAlert(
    id: j['id'] as String,
    type: j['type'] as String,
    vehicleId: j['vehicle_id'] as String?,
    title: j['title'] as String,
    body: j['body'] as String,
    createdAt: DateTime.parse(j['created_at'] as String),
    resolvedAt: j['resolved_at'] == null ? null : DateTime.parse(j['resolved_at'] as String),
  );
}

/// A manager's SMS to a driver: days, never amounts. Kinyarwanda first, then
/// English, like the team's messages. [language]: both, kinyarwanda or english.
String managerMessage(ManagerBike b, DateTime today, {String language = 'both'}) {
  final first = b.driverName.trim().split(RegExp(r'\s+')).first;
  final days = [for (final d in b.owed) d.date];
  final String en, rw;
  if (days.isEmpty) {
    en =
        "Hello $first, a reminder that today's payment for motorcycle ${b.plate} has not been received yet. "
        'Please send it today. Thank you.';
    rw =
        "Muraho $first, turabibutsa ko amafaranga y'uyu munsi ya moto ${b.plate} ataratugeraho. "
        'Mwayohereza uyu munsi. Murakoze.';
  } else {
    en =
        "Hello $first, you haven't paid for ${dayList(days, today)} for motorcycle ${b.plate}. "
        'Please send it as soon as possible. Thank you.';
    final dates = days.map((d) => '${d.day}/${d.month}').join(', ');
    rw =
        'Muraho $first, ntitwakiriye amafaranga ya moto ${b.plate} yo ku itariki $dates. '
        'Turabasaba kuyohereza vuba bishoboka. Murakoze.';
  }
  return switch (language) {
    'english' => en,
    'kinyarwanda' => rw,
    _ => '$rw\n\n$en',
  };
}

/// The periods a manager can pick for reports and the calendar.
enum ManagerPeriod {
  thisWeek('This week'),
  thisMonth('This month'),
  last3Months('Last 3 months'),
  last12Months('Last 12 months'),
  allTime('All time'),
  custom('Custom');

  const ManagerPeriod(this.label);
  final String label;
}

/// The dates [p] covers, up to [today]. [firstDay] is the earliest bike start (for All time);
/// [custom] the dates picked for Custom (clamped to [today]).
(DateTime, DateTime) managerRange(
  ManagerPeriod p,
  DateTime today, {
  required DateTime firstDay,
  (DateTime, DateTime)? custom,
}) => switch (p) {
  ManagerPeriod.thisWeek => (today.subtract(Duration(days: today.weekday - 1)), today),
  ManagerPeriod.thisMonth => (DateTime(today.year, today.month), today),
  ManagerPeriod.last3Months => (DateTime(today.year, today.month - 3, today.day + 1), today),
  ManagerPeriod.last12Months => (DateTime(today.year - 1, today.month, today.day + 1), today),
  ManagerPeriod.allTime => (firstDay.isAfter(today) ? today : firstDay, today),
  ManagerPeriod.custom => (custom?.$1 ?? today, custom == null || custom.$2.isAfter(today) ? today : custom.$2),
};
