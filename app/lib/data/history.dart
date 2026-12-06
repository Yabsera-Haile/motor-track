import '../format.dart';
import 'card_state.dart';
import 'excuses.dart';
import 'models.dart';

/// A due as shown on the vehicle calendar (a row of v_dues).
class DueRow {
  const DueRow({
    required this.id,
    required this.dueDate,
    required this.kind,
    required this.amountDue,
    required this.amountPaid,
    required this.status,
    required this.sentInPeriod,
    DateTime? periodStart,
    DateTime? periodEnd,
    this.paidByCutoff = 0,
    this.excuseId,
    this.excuseKind,
    this.excuseReason,
    this.excuseNote,
    this.arrearsClearedAt,
    this.assignmentId,
    this.writtenOffAmount = 0,
  }) : periodStart = periodStart ?? dueDate,
       periodEnd = periodEnd ?? dueDate;

  final String id;
  final DateTime dueDate;
  final String kind;
  final int amountDue;
  final int amountPaid;
  final DueStatus status;
  final int sentInPeriod;

  /// The days this due covers (one day for daily bikes, a week or a month otherwise).
  final DateTime periodStart;
  final DateTime periodEnd;

  /// What reached this day from payments sent before its Day missed time.
  final int paidByCutoff;

  /// When the day is excused (status excused): the live excuse.
  final String? excuseId;
  final ExcuseKind? excuseKind;
  final ExcuseReason? excuseReason;
  final String? excuseNote;

  /// A missed or partial day paid in full later: when (v_dues.arrears_cleared_at).
  final DateTime? arrearsClearedAt;

  /// The driver's assignment this day belongs to (0.11.0).
  final String? assignmentId;

  /// Taken off the day by a write-off.
  final int writtenOffAmount;

  int get remaining => amountDue - amountPaid;

  bool covers(DateTime day) => !day.isBefore(periodStart) && !day.isAfter(periodEnd);

  factory DueRow.fromRow(Map<String, dynamic> r) => DueRow(
    id: r['id'] as String,
    dueDate: parseDate(r['due_date'] as String),
    kind: r['kind'] as String,
    amountDue: r['amount_due'] as int,
    amountPaid: r['amount_paid'] as int,
    status: dueStatusFromDb(r['status'] as String),
    sentInPeriod: r['sent_in_period'] as int,
    periodStart: r['period_start'] == null ? null : parseDate(r['period_start'] as String),
    periodEnd: r['period_end'] == null ? null : parseDate(r['period_end'] as String),
    paidByCutoff: (r['paid_by_cutoff'] as num?)?.toInt() ?? 0,
    excuseId: r['excuse_id'] as String?,
    excuseKind: r['excuse_id'] == null ? null : ExcuseKind.fromDb(r['excuse_kind'] as String?),
    excuseReason: r['excuse_id'] == null ? null : ExcuseReason.fromDb(r['excuse_reason'] as String?),
    excuseNote: r['excuse_note'] as String?,
    arrearsClearedAt: r['arrears_cleared_at'] == null ? null : DateTime.parse(r['arrears_cleared_at'] as String),
    assignmentId: r['assignment_id'] as String?,
    writtenOffAmount: (r['written_off_amount'] as num?)?.toInt() ?? 0,
  );
}

enum PaymentSource { momo, cash, other }

/// A payment with the days it paid (in date order).
class PaymentRow {
  const PaymentRow({
    required this.id,
    required this.amount,
    required this.paidAt,
    required this.source,
    required this.covers,
    this.txId,
    this.heldById,
    this.recordedById,
    this.note,
    this.forDate,
    this.forArrears = false,
    this.vehicleId,
    this.assignmentId,
    this.forAssignmentId,
    this.elsewhere = const [],
  });

  final String id;
  final int amount;
  final DateTime paidAt;
  final PaymentSource source;
  final List<(DateTime, int)> covers;
  final String? txId;
  final String? heldById;
  final String? recordedById;
  final String? note;

  /// The day the team picked for this payment; null when it is placed automatically.
  final DateTime? forDate;

  /// "Count for arrears": every day that was arrears when it was sent comes first, oldest first.
  /// Ignored when [forDate] is set.
  final bool forArrears;

  /// The bike and assignment it was paid for (0.11.0).
  final String? vehicleId;
  final String? assignmentId;

  /// "Count for an earlier bike": that assignment of the same driver got this money first.
  final String? forAssignmentId;

  /// Days of another bike it paid (vehicle id, day, amount): with [forAssignmentId].
  final List<(String, DateTime, int)> elsewhere;

  /// Placed by a choice of the team, not automatically.
  bool get placedByTeam => forDate != null || forArrears || forAssignmentId != null;

  int get credit => amount - covers.fold<int>(0, (t, c) => t + c.$2) - elsewhere.fold<int>(0, (t, c) => t + c.$3);

  /// The payment's select with its allocations, for [PaymentRow.fromRow].
  static const columns =
      'id, amount, paid_at, source, tx_id, held_by_member_id, recorded_by_member_id, note, for_date, for_arrears, '
      'vehicle_id, assignment_id, for_assignment_id, allocations(amount, dues(due_date, vehicle_id))';

  factory PaymentRow.fromRow(Map<String, dynamic> r) {
    final vehicle = r['vehicle_id'] as String?;
    final all = [
      for (final a in (r['allocations'] as List?) ?? const [])
        (
          (a['dues'] as Map<String, dynamic>)['vehicle_id'] as String?,
          parseDate((a['dues'] as Map<String, dynamic>)['due_date'] as String),
          a['amount'] as int,
        ),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final allocations = [
      for (final a in all)
        if (vehicle == null || a.$1 == null || a.$1 == vehicle) (a.$2, a.$3),
    ];
    return PaymentRow(
      vehicleId: vehicle,
      assignmentId: r['assignment_id'] as String?,
      forAssignmentId: r['for_assignment_id'] as String?,
      elsewhere: [
        for (final a in all)
          if (vehicle != null && a.$1 != null && a.$1 != vehicle) (a.$1!, a.$2, a.$3),
      ],
      id: r['id'] as String,
      amount: r['amount'] as int,
      paidAt: DateTime.parse(r['paid_at'] as String),
      source: PaymentSource.values.byName(r['source'] as String),
      covers: allocations,
      txId: r['tx_id'] as String?,
      heldById: r['held_by_member_id'] as String?,
      recordedById: r['recorded_by_member_id'] as String?,
      note: r['note'] as String?,
      forDate: r['for_date'] == null ? null : parseDate(r['for_date'] as String),
      forArrears: r['for_arrears'] as bool? ?? false,
    );
  }

  /// "Paid Fri 30 Oct + Sat 31 Oct", "Paid Tue 3 Nov · 6,000 credit", "Kept as credit".
  String get coverText {
    if (elsewhere.isNotEmpty) {
      final other = 'Paid ${elsewhere.length} day${elsewhere.length == 1 ? '' : 's'} on an earlier bike';
      final here = covers.isEmpty ? '' : ' + ${covers.map((c) => shortDate(c.$1)).take(3).join(' + ')}';
      return credit > 0 ? '$other$here · ${rwf(credit)} credit' : '$other$here';
    }
    if (covers.isEmpty) return credit > 0 ? 'Kept as credit for later days' : 'Not applied';
    final days = covers.length <= 3
        ? covers.map((c) => shortDate(c.$1)).join(' + ')
        : '${shortDate(covers.first.$1)} to ${shortDate(covers.last.$1)} (${covers.length} days)';
    return credit > 0 ? 'Paid $days · ${rwf(credit)} credit' : 'Paid $days';
  }
}

/// The 35 days on the vehicle calendar: five full weeks, Monday first, ending
/// with the current week.
List<DateTime> calendarDays(DateTime today) {
  final monday = today.subtract(Duration(days: today.weekday - 1));
  final start = monday.subtract(const Duration(days: 28));
  return List.generate(35, (i) => DateTime(start.year, start.month, start.day + i));
}

/// The square for one calendar day. [excused] is a live excuse for a day that has no due yet (the future).
DayCell calendarCell(DateTime day, DueRow? due, Vehicle v, DateTime today, {ExcusedDay? excused}) {
  if (due == null) {
    if (!day.isAfter(today) || day.isBefore(v.startDate) || !v.isActive) return DayCell.none;
    if (excused != null && excused.live) return DayCell.excused;
    if (v.frequency == Frequency.daily && v.restWeekdays.contains(day.weekday)) return DayCell.rest;
    return DayCell.future;
  }
  return dayCell(due.status, paidLater: due.arrearsClearedAt != null);
}

/// The square colour for a due's status (calendar, reports). See [dayCell].
DayCell cellForStatus(DueStatus status, {bool paidLater = false}) => dayCell(status, paidLater: paidLater);

/// The explanation shown when a calendar day is tapped.
(String, String) describeDay(
  DateTime day,
  DueRow? due,
  List<PaymentRow> payments,
  Vehicle v, {
  required DateTime today,
  required String deadline,
  String cutoff = '07:00 next day',
  ExcusedDay? excused,
  String Function(String? memberId)? memberName,
}) {
  final title = '${weekdayShort[day.weekday - 1]} ${dateOnlyLabel(day)}';
  // An excused day: owes nothing. [excused] is its live excuse (the log row), when known.
  if (due?.status == DueStatus.excused || (due == null && excused != null && excused.live)) {
    final reason = due?.excuseReason ?? excused!.reason;
    final kind = due?.excuseKind ?? excused?.kind ?? ExcuseKind.forgiven;
    final note = due?.excuseNote ?? excused?.note;
    final who = excused == null || memberName == null
        ? ''
        : ' Excused by ${memberName(excused.excusedBy)} on ${shortDate(toKigali(excused.createdAt))}.';
    return (
      '$title · ${excuseLabel(reason, kind)}',
      '${kind == ExcuseKind.postponed ? 'Owes nothing today; still owed at the end of the ownership plan.' : 'Owes nothing.'}'
          '${note == null || note.isEmpty ? '' : ' "$note"'}$who',
    );
  }
  if (due == null) {
    if (day.isAfter(today) && v.isActive && !day.isBefore(v.startDate)) {
      final rest = v.frequency == Frequency.daily && v.restWeekdays.contains(day.weekday);
      return rest
          ? ('$title · Rest day', 'No payment expected.')
          : (
              '$title · Upcoming',
              v.frequency == Frequency.daily ? '${rwf(v.amount)} RWF due by $deadline.' : 'No payment due on this day.',
            );
    }
    return (
      '$title · No payment expected',
      day.isBefore(v.startDate) ? 'Before the start date.' : 'Nothing was due on this day.',
    );
  }

  String coveredBy() {
    final by = payments.where((p) => p.covers.any((c) => c.$1 == due.dueDate)).toList()
      ..sort((a, b) => a.paidAt.compareTo(b.paidAt));
    if (by.isEmpty) return 'Covered by credit from an earlier payment.';
    final p = by.last;
    final when = dateOnly(toKigali(p.paidAt)) == due.dueDate
        ? 'at ${kigaliTime(p.paidAt)}'
        : '${shortDate(toKigali(p.paidAt))} at ${kigaliTime(p.paidAt)}';
    return 'Covered by the ${rwf(p.amount)} sent $when.';
  }

  final nothingSent = due.sentInPeriod == 0 && due.kind == 'due' ? 'Nothing was sent that day. ' : '';
  String cleared() => due.arrearsClearedAt == null
      ? '; paid in full later'
      : '; paid in full ${shortDate(toKigali(due.arrearsClearedAt!))} at ${kigaliTime(due.arrearsClearedAt!)}';
  return switch (due.status) {
    DueStatus.rest => ('$title · Rest day', 'No payment expected.'),
    DueStatus.excused => ('$title · Excused', 'Owes nothing.'),
    DueStatus.writtenOff => (
      '$title · Written off',
      '${rwf(due.writtenOffAmount)} RWF written off'
          '${due.amountPaid > 0 ? ' after ${rwf(due.amountPaid)} was paid' : ''}. Nothing more is owed.',
    ),
    DueStatus.onTime => ('$title · Paid on time', '${rwf(due.amountDue)} RWF by $deadline. ${coveredBy()}'),
    DueStatus.late => (
      '$title · Paid late',
      'After the $deadline deadline, before $cutoff. $nothingSent${coveredBy()}',
    ),
    DueStatus.open when due.dueDate.isBefore(today) => (
      '$title · Still open',
      'Nothing received yet. Money sent until $cutoff goes to this day first.',
    ),
    DueStatus.open => (
      '$title · Due ${due.dueDate == today ? 'today' : shortDate(due.dueDate)}',
      due.sentInPeriod > 0
          ? 'The ${rwf(due.sentInPeriod)} sent so far went to earlier days first. ${rwf(due.remaining)} RWF still due by $deadline.'
          : 'Nothing received yet. ${rwf(due.amountDue)} RWF due by $deadline.',
    ),
    DueStatus.partialOpen => (
      '$title · Partly paid',
      '${rwf(due.amountPaid)} of ${rwf(due.amountDue)} received. ${rwf(due.remaining)} RWF still due by $deadline.',
    ),
    DueStatus.partial => (
      '$title · Partly paid',
      due.remaining > 0
          ? '${rwf(due.paidByCutoff)} of ${rwf(due.amountDue)} by $cutoff. ${rwf(due.remaining)} RWF still owed.'
          : '${rwf(due.paidByCutoff)} of ${rwf(due.amountDue)} by $cutoff${cleared()}.',
    ),
    DueStatus.missed when due.arrearsClearedAt != null && due.remaining <= 0 => (
      '$title · Missed · paid ${shortDate(toKigali(due.arrearsClearedAt!))} ${kigaliTime(due.arrearsClearedAt!)}',
      'Nothing reached this day by $cutoff, so it went into arrears; it was paid in full later.',
    ),
    DueStatus.missed => (
      '$title · Missed',
      due.remaining > 0
          ? 'Nothing reached this day by $cutoff. ${rwf(due.remaining)} RWF still owed.'
                '${due.sentInPeriod > 0 ? ' The ${rwf(due.sentInPeriod)} sent that day went to other days.' : ''}'
          : 'Nothing reached this day by $cutoff${cleared()}.',
    ),
  };
}

/// "30 Oct"
String dateOnlyLabel(DateTime d) =>
    '${d.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]}';

/// What a new payment would pay off, in the order the database uses
/// (recompute_vehicle): the day picked for it, then yesterday if it is sent
/// before yesterday's Day missed time, then the day it is sent, then older
/// unpaid days newest first. What is left becomes credit for the next days.
class PaymentPreview {
  const PaymentPreview(this.lines, this.credit);
  final List<(DueRow, int)> lines;
  final int credit;
}

/// [paidAt] is Kigali wall-clock time; [grace] is the Day missed time after
/// the end of a day (TeamSettings.grace).
PaymentPreview previewPayment(
  List<DueRow> open,
  int amount, {
  required DateTime paidAt,
  Duration grace = const Duration(hours: 7),
  DateTime? forDate,
  bool forArrears = false,
}) {
  final at = DateTime.utc(paidAt.year, paidAt.month, paidAt.day, paidAt.hour, paidAt.minute);
  final day = DateTime(paidAt.year, paidAt.month, paidAt.day);
  DateTime cutoffOf(DueRow d) => DateTime.utc(d.dueDate.year, d.dueDate.month, d.dueDate.day + 1).add(grace);
  // "Count for arrears": every day whose Day missed time had passed comes first (oldest first, see below).
  final arrearsFirst = forArrears && forDate == null;
  int rank(DueRow d) {
    final cutoff = cutoffOf(d);
    if (forDate != null && d.covers(forDate)) return 0;
    if (arrearsFirst && d.dueDate.isBefore(day) && !at.isBefore(cutoff)) return 0;
    if (d.dueDate.isBefore(day) && at.isBefore(cutoff)) return 1;
    if (d.covers(day)) return 2;
    if (d.dueDate.isBefore(day)) return 3;
    return 4;
  }

  final sorted = [...open.where((d) => d.kind == 'due')]
    ..sort((a, b) {
      final ra = rank(a), rb = rank(b);
      if (ra != rb) return ra.compareTo(rb);
      // Missed days newest first; everything else (arrears first included) soonest first.
      return ra == 3 ? b.dueDate.compareTo(a.dueDate) : a.dueDate.compareTo(b.dueDate);
    });
  var left = amount;
  final lines = <(DueRow, int)>[];
  for (final d in sorted) {
    if (d.remaining <= 0) continue;
    final pay = left < d.remaining ? left : d.remaining;
    lines.add((d, pay));
    left -= pay;
  }
  return PaymentPreview(lines, left);
}

/// The days that were already arrears when [p] was sent (their Day missed time
/// had passed) and that it can still go to: unpaid ones, and those it pays now.
/// Oldest first. [paidAtKigali] is the payment's Kigali wall-clock time.
List<DateTime> arrearsDays(
  PaymentRow p,
  Iterable<DueRow> dues, {
  required DateTime paidAtKigali,
  required Duration grace,
}) {
  final at = DateTime.utc(
    paidAtKigali.year,
    paidAtKigali.month,
    paidAtKigali.day,
    paidAtKigali.hour,
    paidAtKigali.minute,
    paidAtKigali.second,
  );
  final sentOn = DateTime(paidAtKigali.year, paidAtKigali.month, paidAtKigali.day);
  final paysNow = {for (final c in p.covers) c.$1};
  final out = <DateTime>{};
  for (final d in dues) {
    if (d.kind != 'due' || !d.dueDate.isBefore(sentOn)) continue;
    final cutoff = DateTime.utc(d.dueDate.year, d.dueDate.month, d.dueDate.day + 1).add(grace);
    if (at.isBefore(cutoff)) continue;
    if (d.remaining > 0 || paysNow.contains(d.dueDate)) out.add(d.dueDate);
  }
  return out.toList()..sort();
}
