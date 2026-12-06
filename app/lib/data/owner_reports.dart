// Owner payment reports (owner_report() / owner_arrears() / v_day_ledger).
// Money is in here, so only owners and members load it: the database refuses
// anyone else, and a manager's app never asks.
import '../format.dart';
import 'models.dart';
import 'spells.dart';

int _i(Object? v) => (v as num?)?.toInt() ?? 0;
int? _n(Object? v) => (v as num?)?.toInt();

/// One bike in one week or month.
class PeriodRow {
  const PeriodRow({
    required this.vehicleId,
    required this.plate,
    required this.driverName,
    required this.isActive,
    required this.start,
    required this.end,
    this.daysDue = 0,
    this.onTime = 0,
    this.late = 0,
    this.partial = 0,
    this.missed = 0,
    this.stillOpen = 0,
    this.expected = 0,
    this.collected = 0,
    this.received = 0,
    this.arrearsAddedDays = 0,
    this.arrearsAddedAmount = 0,
    this.arrearsPaidDays = 0,
    this.arrearsPaidAmount = 0,
    this.arrearsEndAmount = 0,
    this.arrearsEndDays = 0,
    this.arrearsOldestDay,
    this.arrearsOldestAgeDays,
    this.avgDaysToClear,
    this.onTimeStreak = 0,
    this.forgivenDays = 0,
    this.postponedDays = 0,
    this.forgivenAmount = 0,
    this.spell,
    this.currentDriverName,
    this.parts = const [],
  });

  final String vehicleId;
  final String plate;
  final String driverName;
  final bool isActive;
  final DateTime start;
  final DateTime end;
  final int daysDue, onTime, late, partial, missed, stillOpen;

  /// [collected]: paid for the period's days, whenever sent (never over [expected]).
  /// [received]: money sent in the period, for any day or kept as credit.
  final int expected, collected, received;
  final int arrearsAddedDays, arrearsAddedAmount, arrearsPaidDays, arrearsPaidAmount;
  final int arrearsEndAmount, arrearsEndDays;
  final DateTime? arrearsOldestDay;
  final int? arrearsOldestAgeDays;
  final double? avgDaysToClear;
  final int onTimeStreak;
  final int forgivenDays, postponedDays, forgivenAmount;

  /// For one driver's part of a bike's row: who, and when.
  final ReportSpell? spell;

  /// Who drives the bike now (bike rows); null: nobody.
  final String? currentDriverName;

  /// The same figures for each driver of the period, newest first. They add
  /// up to the bike's. Empty from servers before 0.12.0.
  final List<PeriodRow> parts;

  /// Days whose outcome is known (on time, late, partial or missed). Rest, excused and still-open days don't count.
  int get settled => onTime + late + partial + missed;

  /// A bike's row; [bike] is set when parsing one of its parts.
  factory PeriodRow.fromJson(Map<String, dynamic> j, {PeriodRow? bike}) => PeriodRow(
    vehicleId: bike?.vehicleId ?? j['vehicle_id'] as String,
    plate: bike?.plate ?? j['plate'] as String,
    driverName: j['driver_name'] as String,
    isActive: j['is_active'] as bool? ?? true,
    start: bike?.start ?? parseDate(j['period_start'] as String),
    end: bike?.end ?? parseDate(j['period_end'] as String),
    spell: bike == null ? null : ReportSpell.fromJson(j),
    currentDriverName: j['current_driver_name'] as String?,
    daysDue: _i(j['days_due']),
    onTime: _i(j['on_time']),
    late: _i(j['late']),
    partial: _i(j['partial']),
    missed: _i(j['missed']),
    stillOpen: _i(j['still_open']),
    expected: _i(j['expected']),
    collected: _i(j['collected']),
    received: _i(j['received']),
    arrearsAddedDays: _i(j['arrears_added_days']),
    arrearsAddedAmount: _i(j['arrears_added_amount']),
    arrearsPaidDays: _i(j['arrears_paid_days']),
    arrearsPaidAmount: _i(j['arrears_paid_amount']),
    arrearsEndAmount: _i(j['arrears_end_amount']),
    arrearsEndDays: _i(j['arrears_end_days']),
    arrearsOldestDay: j['arrears_oldest_day'] == null ? null : parseDate(j['arrears_oldest_day'] as String),
    arrearsOldestAgeDays: _n(j['arrears_oldest_age_days']),
    avgDaysToClear: (j['avg_days_to_clear'] as num?)?.toDouble(),
    onTimeStreak: _i(j['on_time_streak']),
    forgivenDays: _i(j['forgiven_days']),
    postponedDays: _i(j['postponed_days']),
    forgivenAmount: _i(j['forgiven_amount']),
  );

  /// A bike's row with its drivers' parts.
  static PeriodRow parse(Map<String, dynamic> j) {
    final bike = PeriodRow.fromJson(j);
    final parts = [
      for (final p in (j['parts'] as List? ?? const [])) PeriodRow.fromJson((p as Map).cast(), bike: bike),
    ];
    return parts.isEmpty ? bike : bike._withParts(parts);
  }

  PeriodRow _withParts(List<PeriodRow> parts) => PeriodRow(
    vehicleId: vehicleId,
    plate: plate,
    driverName: driverName,
    isActive: isActive,
    start: start,
    end: end,
    daysDue: daysDue,
    onTime: onTime,
    late: late,
    partial: partial,
    missed: missed,
    stillOpen: stillOpen,
    expected: expected,
    collected: collected,
    received: received,
    arrearsAddedDays: arrearsAddedDays,
    arrearsAddedAmount: arrearsAddedAmount,
    arrearsPaidDays: arrearsPaidDays,
    arrearsPaidAmount: arrearsPaidAmount,
    arrearsEndAmount: arrearsEndAmount,
    arrearsEndDays: arrearsEndDays,
    arrearsOldestDay: arrearsOldestDay,
    arrearsOldestAgeDays: arrearsOldestAgeDays,
    avgDaysToClear: avgDaysToClear,
    onTimeStreak: onTimeStreak,
    forgivenDays: forgivenDays,
    postponedDays: postponedDays,
    forgivenAmount: forgivenAmount,
    currentDriverName: currentDriverName,
    parts: parts,
  );
}

int? pctOf(int part, int whole) => whole <= 0 ? null : (100 * part / whole).round();

/// The fleet in one week or month: every bike added up.
class FleetPeriod {
  const FleetPeriod(this.start, this.end, this.rows);
  final DateTime start;
  final DateTime end;
  final List<PeriodRow> rows;

  int _sum(int Function(PeriodRow) f) => rows.fold(0, (t, r) => t + f(r));
  int get collected => _sum((r) => r.collected);
  int get expected => _sum((r) => r.expected);
  int? get collectionPct => pctOf(collected, expected);
  int get arrearsEnd => _sum((r) => r.arrearsEndAmount);
  int get arrearsAdded => _sum((r) => r.arrearsAddedAmount);
  int get arrearsPaid => _sum((r) => r.arrearsPaidAmount);
  int? get onTimePct => pctOf(_sum((r) => r.onTime), _sum((r) => r.settled));
}

/// Week over week (or month over month), oldest first.
List<FleetPeriod> fleetByPeriod(List<PeriodRow> rows) {
  final by = <DateTime, List<PeriodRow>>{};
  for (final r in rows) {
    (by[r.start] ??= []).add(r);
  }
  return [
    for (final e in (by.entries.toList()..sort((a, b) => a.key.compareTo(b.key))))
      FleetPeriod(e.key, e.value.first.end, e.value),
  ];
}

/// One driver on one bike over the whole range, for the ranking: his own
/// days only (an assignment), never mixed with the bike's other drivers.
class DriverTotal {
  const DriverTotal(this.rows);
  final List<PeriodRow> rows;

  PeriodRow get _first => rows.first;
  String get vehicleId => _first.vehicleId;
  String get plate => _first.plate;
  String get driverName => _first.driverName;
  bool get isActive => _first.isActive && (spell?.isCurrent ?? true);

  /// Who and when (null from servers before 0.12.0: then it's the whole bike).
  ReportSpell? get spell => _first.spell;
  String? get assignmentId => spell?.assignmentId;
  int _sum(int Function(PeriodRow) f) => rows.fold(0, (t, r) => t + f(r));
  int get onTime => _sum((r) => r.onTime);
  int get late => _sum((r) => r.late);
  int get partial => _sum((r) => r.partial);
  int get missed => _sum((r) => r.missed);
  int get settled => _sum((r) => r.settled);
  int? get onTimePct => pctOf(onTime, settled);
  int? get collectionPct => pctOf(_sum((r) => r.collected), _sum((r) => r.expected));
  int get forgivenDays => _sum((r) => r.forgivenDays);
  int get postponedDays => _sum((r) => r.postponedDays);
  int get forgivenAmount => _sum((r) => r.forgivenAmount);

  /// His spell in the last period he's listed in: what he still owed at its end.
  ReportSpell? get lastSpell => (rows.toList()..sort((a, b) => a.start.compareTo(b.start))).last.spell;

  /// "still owes 6,000 RWF · 1 day (Tue 24 Nov)" for a former driver who owed at the end of the range.
  String? get stillOwes =>
      spell?.isFormer == true && lastSpell != null ? stillOwesText(lastSpell!, amounts: true) : null;

  /// The streak at the end of the range (the last period's).
  int get onTimeStreak => (rows.toList()..sort((a, b) => a.start.compareTo(b.start))).last.onTimeStreak;
}

/// Drivers by on-time rate, best first; ties by fewer missed days, then plate.
/// Drivers with no settled day yet come last.
List<DriverTotal> rankDrivers(List<PeriodRow> rows) {
  final by = <String, List<PeriodRow>>{};
  // A server that splits by driver leaves parts empty only for a period before the bike's
  // first driver: nothing to rank. Only an older server (no parts at all) is ranked per bike.
  final split = rows.any((r) => r.parts.isNotEmpty);
  for (final r in rows) {
    if (r.parts.isEmpty) {
      if (!split) (by[r.vehicleId] ??= []).add(r);
    } else {
      for (final p in r.parts) {
        (by[p.spell!.assignmentId] ??= []).add(p);
      }
    }
  }
  return [for (final v in by.values) DriverTotal(v)]..sort((a, b) {
    final pa = a.onTimePct ?? -1, pb = b.onTimePct ?? -1;
    if (pa != pb) return pb.compareTo(pa);
    if (a.missed != b.missed) return a.missed.compareTo(b.missed);
    return a.plate.compareTo(b.plate);
  });
}

/// The ranking screen's three lists. [ranked]: current drivers with counted days
/// (on time, late, partial or missed), best first; only they get a rank.
/// [noDays]: current or next drivers with none yet ("No days yet").
/// [former]: drivers who left, in their own section, same order, unranked.
typedef RankingSections = ({List<DriverTotal> ranked, List<DriverTotal> noDays, List<DriverTotal> former});

RankingSections rankingSections(List<PeriodRow> rows) {
  final all = rankDrivers(rows);
  final current = [
    for (final d in all)
      if (d.spell?.isFormer != true) d,
  ];
  return (
    ranked: [
      for (final d in current)
        if (d.settled > 0) d,
    ],
    noDays: [
      for (final d in current)
        if (d.settled == 0) d,
    ],
    former: [
      for (final d in all)
        if (d.spell?.isFormer == true) d,
    ],
  );
}

/// A bike in the arrears report (owner_arrears()).
class ArrearsRow {
  const ArrearsRow({
    required this.vehicleId,
    required this.plate,
    required this.driverName,
    required this.phone,
    required this.isActive,
    this.owed = 0,
    this.daysOwed = 0,
    this.oldestDay,
    this.oldestAgeDays,
    this.paidBack = 0,
    this.daysCleared = 0,
    this.assignmentId,
    this.driverId,
    this.ended = false,
    this.endDate,
  });

  /// One row per driver's time on a bike (0.11.0): a former driver's arrears stay on his bike.
  final String? assignmentId;
  final String? driverId;
  final bool ended;
  final DateTime? endDate;

  final String vehicleId;
  final String plate;
  final String driverName;
  final String phone;
  final bool isActive;
  final int owed;
  final int daysOwed;
  final DateTime? oldestDay;
  final int? oldestAgeDays;
  final int paidBack;
  final int daysCleared;

  factory ArrearsRow.fromJson(Map<String, dynamic> j) => ArrearsRow(
    vehicleId: j['vehicle_id'] as String,
    plate: j['plate'] as String,
    driverName: j['driver_name'] as String,
    phone: j['phone'] as String? ?? '',
    isActive: j['is_active'] as bool? ?? true,
    owed: _i(j['owed']),
    daysOwed: _i(j['days_owed']),
    oldestDay: j['oldest_day'] == null ? null : parseDate(j['oldest_day'] as String),
    oldestAgeDays: _n(j['oldest_age_days']),
    paidBack: _i(j['paid_back']),
    daysCleared: _i(j['days_cleared']),
    assignmentId: j['assignment_id'] as String?,
    driverId: j['driver_id'] as String?,
    ended: j['ended'] as bool? ?? false,
    endDate: j['end_date'] == null ? null : parseDate(j['end_date'] as String),
  );

  /// "RD 202 B · Didier (former, until 29 Nov)"
  String get title =>
      '$plate · $driverName${ended ? ' (former${endDate == null ? '' : ', until ${shortDate(endDate!)}'})' : ''}';
}

/// Who owes most first, then the oldest debt; bikes owing nothing last (by plate).
List<ArrearsRow> sortArrears(List<ArrearsRow> rows) => [...rows]
  ..sort((a, b) {
    if (a.owed != b.owed) return b.owed.compareTo(a.owed);
    final aa = a.oldestAgeDays ?? -1, ba = b.oldestAgeDays ?? -1;
    if (aa != ba) return ba.compareTo(aa);
    return a.plate.compareTo(b.plate);
  });

/// One day of the driver detail calendar (v_day_ledger.outcome).
class LedgerDay {
  const LedgerDay(this.day, this.outcome, {this.paidLater = false});
  final DateTime day;
  final DueStatus outcome;

  /// Missed, then paid in full later (arrears paid off).
  final bool paidLater;

  factory LedgerDay.fromJson(Map<String, dynamic> j) => LedgerDay(
    parseDate(j['day'] as String),
    dueStatusFromDb(j['outcome'] as String? ?? 'rest'),
    paidLater: j['arrears_cleared_at'] != null,
  );
}
