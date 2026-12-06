import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../format.dart';
import 'card_state.dart' show DayCell;
import 'history.dart' show cellForStatus;
import 'models.dart';
import 'spells.dart';

// ---------------------------------------------------------------------------
// The period a report covers
// ---------------------------------------------------------------------------

enum PeriodKind { today, week, month, pickedMonth, custom }

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// The days a report covers: Kigali dates, both ends included, never past today.
class ReportPeriod {
  const ReportPeriod._(this.kind, this.from, this.to);

  final PeriodKind kind;
  final DateTime from;
  final DateTime to;

  factory ReportPeriod.today(DateTime today) => ReportPeriod._(PeriodKind.today, today, today);

  /// Monday to today.
  factory ReportPeriod.thisWeek(DateTime today) =>
      ReportPeriod._(PeriodKind.week, DateTime(today.year, today.month, today.day - (today.weekday - 1)), today);

  /// The 1st to today.
  factory ReportPeriod.thisMonth(DateTime today) =>
      ReportPeriod._(PeriodKind.month, DateTime(today.year, today.month), today);

  /// A whole month, cut at today when it is the current one.
  factory ReportPeriod.month(int year, int month, DateTime today) {
    final last = DateTime(year, month + 1, 0);
    return ReportPeriod._(PeriodKind.pickedMonth, DateTime(year, month), last.isAfter(today) ? today : last);
  }

  factory ReportPeriod.custom(DateTime from, DateTime to, DateTime today) {
    final a = dateOnly(from), b = dateOnly(to);
    return ReportPeriod._(PeriodKind.custom, a, b.isAfter(today) ? today : b);
  }

  /// "Today", "This week" and "This month" move with the date; the others stay put.
  ReportPeriod refreshed(DateTime today) => switch (kind) {
    PeriodKind.today => ReportPeriod.today(today),
    PeriodKind.week => ReportPeriod.thisWeek(today),
    PeriodKind.month => ReportPeriod.thisMonth(today),
    _ => this,
  };

  int get dayCount => daysBetween(from, to) + 1;

  List<DateTime> get days => List.generate(dayCount, (i) => DateTime(from.year, from.month, from.day + i));

  bool contains(DateTime day) => !day.isBefore(from) && !day.isAfter(to);

  /// "1 – 31 Oct 2026"
  String get label => rangeLabel(from, to);

  /// "October 2026"
  String get monthLabel => DateFormat('MMMM yyyy', 'en_US').format(from);

  /// "October" for a month, otherwise null.
  String? get monthName => kind == PeriodKind.pickedMonth || kind == PeriodKind.month
      ? DateFormat('MMMM', 'en_US').format(from)
      : null;

  @override
  bool operator ==(Object other) => other is ReportPeriod && other.kind == kind && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(kind, from, to);
}

/// Whole days from [a] to [b], ignoring the phone's daylight saving.
int daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

/// "Wed 4 Nov 2026", "1 – 31 Oct 2026", "28 Sep – 4 Nov 2026", "28 Dec 2025 – 4 Jan 2026".
String rangeLabel(DateTime a, DateTime b) {
  String dm(DateTime d) => '${d.day} ${_months[d.month - 1]}';
  if (a == b) return '${weekdayShort[a.weekday - 1]} ${dm(a)} ${a.year}';
  if (a.year == b.year && a.month == b.month) return '${a.day} – ${dm(b)} ${b.year}';
  if (a.year == b.year) return '${dm(a)} – ${dm(b)} ${b.year}';
  return '${dm(a)} ${a.year} – ${dm(b)} ${b.year}';
}

/// 24000 -> "24k", 1500000 -> "1.5M", for chart axes.
String compactRwf(num n) {
  String trim(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  if (n.abs() >= 1000000) return '${trim(n / 1000000)}M';
  if (n.abs() >= 1000) return '${trim(n / 1000)}k';
  return trim(n.toDouble());
}

/// A round axis top at or above [peak] whose half is round too.
int niceTop(int peak) {
  if (peak <= 0) return 6000;
  final unit = math.pow(10, (math.log(peak) / math.ln10).floor()).toDouble();
  for (final m in const [1, 1.2, 1.6, 2, 2.4, 3, 4, 5, 6, 8, 10]) {
    // 2.4 × 10,000 can come out a hair under 24,000 in floating point.
    if (m * unit + 1e-6 >= peak) return (m * unit).round();
  }
  return (10 * unit).round();
}

/// [a] as a whole percentage of [b]; null when nothing was expected.
int? percent(int a, int b) => b == 0 ? null : (a * 100 / b).round();

// ---------------------------------------------------------------------------
// Rows fetched for a report
// ---------------------------------------------------------------------------

/// A vehicle that isn't deleted. Deleting is for mistakes, so deleted
/// vehicles and their money are left out of reports entirely.
class ReportVehicle {
  const ReportVehicle({
    required this.id,
    required this.plate,
    required this.driverName,
    required this.startDate,
    this.isActive = true,
  });

  final String id;
  final String plate;
  final String driverName;
  final DateTime startDate;

  /// Switched off: still listed, with whatever it owed or paid.
  final bool isActive;

  static const columns = 'id, plate, driver_name, start_date, is_active';

  factory ReportVehicle.fromRow(Map<String, dynamic> r) => ReportVehicle(
    id: r['id'] as String,
    plate: r['plate'] as String,
    driverName: r['driver_name'] as String,
    startDate: parseDate(r['start_date'] as String),
    isActive: r['is_active'] as bool,
  );
}

/// One day (or week, or month) a vehicle owed, from v_dues.
class ReportDue {
  const ReportDue({
    required this.vehicleId,
    required this.day,
    required this.amountDue,
    required this.status,
    this.paidByCutoff = 0,
    this.excuseKind,
    this.paidLaterAt,
    this.assignmentId,
    this.amountPaid = 0,
  });

  final String vehicleId;

  /// Whose day it was (null from servers before 0.11.0).
  final String? assignmentId;
  final DateTime day;
  /// What the day owed (a written-off part included: it was owed, then forgiven).
  final int amountDue;

  /// What has been paid for this day so far, whenever it was sent (never more than [amountDue]).
  final int amountPaid;
  final DueStatus status;

  /// A missed day paid in full later: when.
  final DateTime? paidLaterAt;

  /// forgiven or postponed, for an excused day.
  final String? excuseKind;

  /// Money the driver sent during this due's period, wherever it went.
  /// What reached this day from payments sent before its Day missed time.
  final int paidByCutoff;

  static const columns =
      'vehicle_id, assignment_id, due_date, amount_due, amount_paid, written_off_amount, status, paid_by_cutoff, '
      'excuse_kind, arrears_cleared_at';

  factory ReportDue.fromRow(Map<String, dynamic> r) => ReportDue(
    vehicleId: r['vehicle_id'] as String,
    assignmentId: r['assignment_id'] as String?,
    day: parseDate(r['due_date'] as String),
    amountDue: (r['amount_due'] as num).toInt() + ((r['written_off_amount'] as num?)?.toInt() ?? 0),
    amountPaid: (r['amount_paid'] as num?)?.toInt() ?? 0,
    status: dueStatusFromDb(r['status'] as String),
    paidByCutoff: (r['paid_by_cutoff'] as num).toInt(),
    excuseKind: r['excuse_kind'] as String?,
    paidLaterAt: r['arrears_cleared_at'] == null ? null : DateTime.parse(r['arrears_cleared_at'] as String),
  );

  bool get isRest => status == DueStatus.rest;

  /// Excused by the owner: owes nothing, never missed or late.
  bool get isExcused => status == DueStatus.excused;
  bool get isPostponed => isExcused && excuseKind == 'postponed';
  bool get isForgiven => isExcused && !isPostponed;

  /// The day is over, it wasn't covered in time, and nothing reached it before
  /// its Day missed time. Days paid ahead by credit, or by money sent the next
  /// morning before that time, don't count.
  bool get missed => status == DueStatus.missed;

  /// Partly paid by its Day missed time: counts against the on-time rate, not as missed.
  bool get partial => status == DueStatus.partial;

  /// Paid in full after the deadline, before the Day missed time.
  bool get paidLate => status == DueStatus.late;

  bool get onTime => status == DueStatus.onTime;
}

class ReportPayment {
  const ReportPayment({required this.vehicleId, required this.amount, required this.day, this.assignmentId});

  final String vehicleId;

  /// The driver (assignment) who paid it.
  final String? assignmentId;
  final int amount;

  /// The Kigali date it was paid.
  final DateTime day;

  static const columns = 'vehicle_id, assignment_id, amount, paid_at';

  factory ReportPayment.fromRow(Map<String, dynamic> r) => ReportPayment(
    vehicleId: r['vehicle_id'] as String,
    assignmentId: r['assignment_id'] as String?,
    amount: (r['amount'] as num).toInt(),
    day: dateOnly(toKigali(DateTime.parse(r['paid_at'] as String))),
  );
}

/// Everything fetched for one period. Dues and payments of vehicles not in
/// [vehicles] (deleted ones) are dropped.
class ReportData {
  ReportData({
    required this.vehicles,
    required List<ReportDue> dues,
    required List<ReportPayment> payments,
    required this.deposits,
  }) : dues = dues.where((d) => _ids(vehicles).contains(d.vehicleId)).toList(),
       payments = payments.where((p) => _ids(vehicles).contains(p.vehicleId)).toList();

  final List<ReportVehicle> vehicles;
  final List<ReportDue> dues;
  final List<ReportPayment> payments;
  final List<Deposit> deposits;

  static Set<String> _ids(List<ReportVehicle> vehicles) => {for (final v in vehicles) v.id};
}

// ---------------------------------------------------------------------------
// Collections
// ---------------------------------------------------------------------------

/// Figures of one driver's days on a bike in the period (or a whole bike's).
/// [collected] is what was paid FOR the period's days (whenever it was sent),
/// so a period with an unpaid day never shows 100%.
class Tally {
  int collected = 0;

  /// Money he sent in the period, for any day (only to show a paid-back amount).
  int received = 0;
  int expected = 0;
  int onTime = 0;
  int missed = 0;
  int late = 0;
  int partial = 0;

  /// Days whose outcome is known: on time, late, partly paid or missed.
  int get settled => onTime + late + partial + missed;
  int? get rate => percent(collected, expected);
  int? get onTimePct => percent(onTime, settled);
  int? get latePct => percent(late, settled);
  int? get missedPct => percent(missed, settled);
}

/// One driver of a bike in the period.
class DriverTally extends Tally {
  DriverTally(this.spell);
  final ReportSpell spell;
}

class VehicleTotals {
  VehicleTotals(this.vehicle, {this.drivers = const [], this.currentDriverName});

  final ReportVehicle vehicle;

  /// Each driver of the period, newest first (empty when the drivers aren't known).
  final List<DriverTally> drivers;

  /// Who drives it now; null: nobody.
  final String? currentDriverName;

  /// The period's drivers (who drove or paid in it), and former drivers listed
  /// only for what they still owe.
  List<DriverTally> get mainDrivers => [for (final d in drivers) if (!d.spell.owesOnly) d];
  List<DriverTally> get owing => [for (final d in drivers) if (d.spell.owesOnly) d];

  /// "TD 912 S · Didier" + former, or "TD 912 S" with "2 drivers in this period".
  SpellHeader get header => drivers.isEmpty
      ? SpellHeader(title: '${vehicle.plate} · ${vehicle.driverName}')
      : SpellHeader.of(vehicle.plate, [for (final d in drivers) d.spell], currentDriverName);
  /// Paid for the period's days (whenever it was sent), never more than they owed.
  int collected = 0;

  /// Money sent in the period, for any day or kept as credit.
  int received = 0;
  int expected = 0;
  int missed = 0;
  int late = 0;
  int partial = 0;
  int rest = 0;

  /// Excused days, counted apart: forgiven (not charged) and postponed (owed at the end of an ownership plan).
  int forgiven = 0;
  int postponed = 0;

  int? get rate => percent(collected, expected);
}

enum BucketSize { day, week, month }

/// One bar of the "Collected" chart: what was paid for its days / what they owed.
class Bucket {
  Bucket(this.start, this.label);

  final DateTime start;

  /// Axis label, or '' when this bar has none.
  final String label;
  int collected = 0;
  int expected = 0;
}

class CollectionsReport {
  CollectionsReport._({
    required this.period,
    required this.vehicles,
    required this.rows,
    required this.owedNow,
    required this.bucketSize,
    required this.buckets,
    required this.calendar,
  });

  final ReportPeriod period;

  /// Every vehicle that had started by the end of the period, switched off
  /// or not (the filter chips).
  final List<ReportVehicle> vehicles;

  /// The chosen ones, with their totals.
  final List<VehicleTotals> rows;
  final int owedNow;
  final BucketSize bucketSize;
  final List<Bucket> buckets;

  /// Per vehicle id: one square per day of the period.
  final Map<String, List<DayCell>> calendar;

  int get collected => rows.fold(0, (t, r) => t + r.collected);

  /// Money sent in the period by the chosen bikes' drivers, for any day.
  int get received => rows.fold(0, (t, r) => t + r.received);
  int get expected => rows.fold(0, (t, r) => t + r.expected);
  int get missed => rows.fold(0, (t, r) => t + r.missed);
  int get late => rows.fold(0, (t, r) => t + r.late);
  int get partial => rows.fold(0, (t, r) => t + r.partial);
  int get rest => rows.fold(0, (t, r) => t + r.rest);
  int get forgiven => rows.fold(0, (t, r) => t + r.forgiven);
  int get postponed => rows.fold(0, (t, r) => t + r.postponed);
  int? get rate => percent(collected, expected);

  /// The calendar is only readable for up to about two months.
  bool get showCalendar => period.dayCount >= 2 && period.dayCount <= 62;

  /// One line under the numbers: who missed most, or that nobody did.
  String get insight {
    final worst = rows.where((r) => r.missed > 0).toList()..sort((a, b) => b.missed.compareTo(a.missed));
    if (worst.isNotEmpty) {
      final w = worst.first;
      final days = w.missed == 1 ? '1 day' : '${w.missed} days';
      return rows.length == 1
          ? '$days with nothing paid in time.'
          : 'Most missed days: ${w.vehicle.plate}, $days with nothing paid in time.';
    }
    if (late > 0) return 'No missed days. ${late == 1 ? '1 day was' : '$late days were'} paid late.';
    return 'No missed days in this period.';
  }

  /// [only] is the chosen vehicle ids (null = all). [owed] is what each
  /// vehicle owes right now, from Home. [assignments] (who drove which bike
  /// when) splits each bike by its drivers in the period.
  factory CollectionsReport.build(
    ReportData data,
    ReportPeriod period, {
    Set<String>? only,
    Map<String, int> owed = const {},
    List<Assignment> assignments = const [],
    DateTime? today,
  }) {
    final dues = data.dues.where((d) => period.contains(d.day)).toList();
    final payments = data.payments.where((p) => period.contains(p.day)).toList();

    final present = {
      for (final d in dues) d.vehicleId,
      for (final p in payments) p.vehicleId,
      // As the server's reports: a bike whose first driver started by the period's end, even if
      // its start date (the current driver's) is later, e.g. between two drivers.
      for (final a in assignments)
        if (!a.startDate.isAfter(period.to)) a.vehicleId,
    };
    // Active ones first, then switched off; by plate.
    final vehicles = data.vehicles.where((v) => present.contains(v.id) || !v.startDate.isAfter(period.to)).toList()
      ..sort((a, b) => a.isActive != b.isActive ? (a.isActive ? -1 : 1) : a.plate.compareTo(b.plate));

    var chosen = only == null ? vehicles : vehicles.where((v) => only.contains(v.id)).toList();
    if (chosen.isEmpty) chosen = vehicles;
    final ids = {for (final v in chosen) v.id};

    final now = today ?? kigaliToday();
    final rows = {
      for (final v in chosen)
        v.id: () {
          final (spells, current) = periodSpells(v.id, assignments, period, payments, now);
          return VehicleTotals(v, drivers: [for (final s in spells) DriverTally(s)], currentDriverName: current);
        }(),
    };
    final tallies = {
      for (final r in rows.values)
        for (final d in r.drivers) d.spell.assignmentId: d,
    };
    for (final p in payments) {
      tallies[p.assignmentId]?.received += p.amount;
      rows[p.vehicleId]?.received += p.amount;
    }
    for (final d in dues) {
      final t = tallies[d.assignmentId];
      if (t != null && !d.isRest && !d.isExcused) {
        t.expected += d.amountDue;
        t.collected += d.amountPaid;
        if (d.onTime) t.onTime++;
        if (d.missed) t.missed++;
        if (d.partial) t.partial++;
        if (d.paidLate) t.late++;
      }
      final r = rows[d.vehicleId];
      if (r == null) continue;
      if (d.isRest) {
        r.rest++;
      } else if (d.isPostponed) {
        r.postponed++;
      } else if (d.isForgiven) {
        r.forgiven++;
      } else {
        r.expected += d.amountDue;
        r.collected += d.amountPaid;
      }
      if (d.missed) r.missed++;
      if (d.partial) r.partial++;
      if (d.paidLate) r.late++;
    }

    // Bars: days for up to ~6 weeks, then weeks for up to ~6 months, then months.
    final n = period.dayCount;
    final size = n <= 45
        ? BucketSize.day
        : n <= 183
        ? BucketSize.week
        : BucketSize.month;
    DateTime startOf(DateTime d) => switch (size) {
      BucketSize.day => d,
      BucketSize.week => DateTime(d.year, d.month, d.day - (d.weekday - 1)),
      BucketSize.month => DateTime(d.year, d.month),
    };
    // Each bar's start, and the first day of the period that falls in it.
    final starts = <DateTime, DateTime>{};
    for (final day in period.days) {
      starts.putIfAbsent(startOf(day), () => day);
    }
    // Label about every 4th to 7th bar, so labels never overlap.
    final every = switch (size) {
      BucketSize.day => 7,
      BucketSize.week => starts.length <= 13 ? 2 : 4,
      BucketSize.month => starts.length <= 7 ? 1 : 2,
    };
    final buckets = <DateTime, Bucket>{
      for (final (i, MapEntry(key: s, value: day)) in starts.entries.indexed)
        s: Bucket(
          s,
          i % every != 0
              ? ''
              : switch (size) {
                  BucketSize.day => '${day.day}',
                  BucketSize.week => '${day.day} ${_months[day.month - 1]}',
                  BucketSize.month => _months[s.month - 1],
                },
        ),
    };
    for (final d in dues) {
      if (ids.contains(d.vehicleId) && !d.isRest && !d.isExcused) {
        buckets[startOf(d.day)]
          ?..expected += d.amountDue
          ..collected += d.amountPaid;
      }
    }

    final byDay = {for (final d in dues) (d.vehicleId, d.day): d};
    final calendar = {
      for (final v in chosen)
        v.id: [
          for (final day in period.days)
            if (byDay[(v.id, day)] case final d?) cellForStatus(d.status, paidLater: d.paidLaterAt != null) else DayCell.none,
        ],
    };

    return CollectionsReport._(
      period: period,
      vehicles: vehicles,
      rows: rows.values.toList(),
      owedNow: chosen.fold(0, (t, v) => t + (owed[v.id] ?? 0)),
      bucketSize: size,
      buckets: buckets.values.toList(),
      calendar: calendar,
    );
  }
}

/// Who to show for [vehicleId] in [period], newest first, and who drives it
/// now. The same rule as the database's private.report_spells(): everyone who
/// drove it in the period, the current driver when the period runs up to
/// today, and anyone whose payment in the period counts for the bike. So the
/// bike's money is always the sum of its drivers'. Also a former driver who
/// left before the period and still owes (owesOnly): this report's "owed now"
/// counts his days, so he is named under the bike with what he owes now.
(List<ReportSpell>, String?) periodSpells(
  String vehicleId,
  List<Assignment> assignments,
  ReportPeriod period,
  List<ReportPayment> payments,
  DateTime today,
) {
  final mine = assignments.where((a) => a.vehicleId == vehicleId).toList()
    ..sort((a, b) => a.startDate.compareTo(b.startDate));
  if (mine.isEmpty) return (const [], null);
  final open = mine.where((a) => !a.ended).toList();
  final current = open.where((a) => a.state == AssignmentState.current).firstOrNull ?? open.firstOrNull;
  final paid = {
    for (final p in payments)
      if (p.vehicleId == vehicleId) p.assignmentId,
  };
  final spells = <ReportSpell>[];
  for (final a in mine.reversed) {
    final overlaps = !a.startDate.isAfter(period.to) && (a.endDate == null || !a.endDate!.isBefore(period.from));
    final isCurrent = a.id == current?.id;
    final listed = overlaps || (isCurrent && !period.to.isBefore(today)) || paid.contains(a.id);
    final owes = a.ended && a.daysOwed > 0 && a.endDate != null && a.endDate!.isBefore(period.from);
    if (!listed && !owes) continue;
    spells.add(
      ReportSpell(
        assignmentId: a.id,
        driverId: a.driverId,
        driverName: a.driverName,
        startDate: a.startDate,
        endDate: a.endDate,
        shownFrom: overlaps ? (a.startDate.isAfter(period.from) ? a.startDate : period.from) : null,
        shownTo: overlaps ? (a.endDate != null && a.endDate!.isBefore(period.to) ? a.endDate : period.to) : null,
        state: isCurrent
            ? SpellState.current
            : a.ended
            ? SpellState.former
            : SpellState.upcoming,
        owesOnly: !listed,
        owesDays: a.ended ? a.daysOwed : 0,
        owesOldest: a.ended ? a.oldestOwed : null,
        owesAmount: a.ended ? a.owed : null,
      ),
    );
  }
  return (spells, current?.driverName);
}

// ---------------------------------------------------------------------------
// Deposits
// ---------------------------------------------------------------------------

class DepositsReport {
  DepositsReport._({
    required this.period,
    required this.collected,
    required this.deposited,
    required this.fees,
    required this.history,
    required this.running,
  });

  final ReportPeriod period;

  /// Rent received in the period, all vehicles.
  final int collected;
  final int deposited;
  final int fees;

  /// Deposits made in the period, newest first.
  final List<Deposit> history;

  /// Per day: running totals of money collected, and of money deposited
  /// (with fees, so the gap between them is what isn't deposited yet).
  final List<(DateTime, int, int)> running;

  /// The period's money not deposited (negative when deposits also covered
  /// money collected earlier).
  int get notDeposited => collected - deposited - fees;

  factory DepositsReport.build(ReportData data, ReportPeriod period) {
    final payments = data.payments.where((p) => period.contains(p.day)).toList();
    final deposits = data.deposits.where((d) => period.contains(d.depositedOn)).toList()
      ..sort((a, b) => b.depositedOn.compareTo(a.depositedOn));

    final inByDay = <DateTime, int>{};
    for (final p in payments) {
      inByDay[p.day] = (inByDay[p.day] ?? 0) + p.amount;
    }
    final outByDay = <DateTime, int>{};
    for (final d in deposits) {
      outByDay[d.depositedOn] = (outByDay[d.depositedOn] ?? 0) + d.amount + d.fee;
    }
    var c = 0, o = 0;
    final running = [
      for (final day in period.days) (day, c += inByDay[day] ?? 0, o += outByDay[day] ?? 0),
    ];

    return DepositsReport._(
      period: period,
      collected: payments.fold(0, (t, p) => t + p.amount),
      deposited: deposits.fold(0, (t, d) => t + d.amount),
      fees: deposits.fold(0, (t, d) => t + d.fee),
      history: deposits,
      running: running,
    );
  }
}
