// Home → "Collected today" → the Payments page: every payment received on one
// Kigali day, and what each one paid. Pure logic, so it can be tested; the
// screen is ui/day_payments_screen.dart.
//
// The page's total is the Home card's "Collected today" (v_vehicle_today
// .received_today): every non-removed payment received that day on a bike that
// isn't deleted, from any driver. Each payment is split by where its money went:
//   for that day's days   days whose period contains the received day
//   for earlier days      days before it: the grace window (after midnight, before
//                         the Day missed time, so counted for yesterday) or arrears
//   extra / credit        money no day took yet, or that later days took
// The three always add up to the total.
import '../format.dart';
import 'history.dart' show PaymentSource;
import 'models.dart' show Assignment;

/// One day a payment paid.
class PaidPart {
  const PaidPart({required this.vehicleId, required this.dueDate, required this.periodStart, required this.amount});

  final String? vehicleId;
  final DateTime dueDate;
  final DateTime periodStart;
  final int amount;
}

/// Where a part of a payment went, seen from the day it was received.
enum PartKind {
  /// A day whose period contains the received day.
  thatDay,

  /// An earlier day still in its grace window when the money came (after
  /// midnight, before the Day missed time): it counts for that day.
  grace,

  /// An earlier day that had already become arrears (or a day on an earlier bike).
  arrears,

  /// A day after the received day: the money was credit then.
  later,
}

class DayPayment {
  const DayPayment({
    required this.id,
    required this.amount,
    required this.paidAt,
    required this.source,
    required this.vehicleId,
    required this.parts,
    this.assignmentId,
    this.txId,
    this.heldById,
  });

  final String id;
  final int amount;
  final DateTime paidAt;
  final PaymentSource source;
  final String vehicleId;
  final String? assignmentId;
  final String? txId;
  final String? heldById;

  /// The days it paid, in date order.
  final List<PaidPart> parts;

  static const columns =
      'id, amount, paid_at, source, tx_id, held_by_member_id, vehicle_id, assignment_id, '
      'allocations(amount, dues(due_date, period_start, vehicle_id))';

  factory DayPayment.fromRow(Map<String, dynamic> r) => DayPayment(
    id: r['id'] as String,
    amount: r['amount'] as int,
    paidAt: DateTime.parse(r['paid_at'] as String),
    source: PaymentSource.values.byName(r['source'] as String),
    vehicleId: r['vehicle_id'] as String,
    assignmentId: r['assignment_id'] as String?,
    txId: r['tx_id'] as String?,
    heldById: r['held_by_member_id'] as String?,
    parts: [
      for (final a in (r['allocations'] as List?) ?? const [])
        PaidPart(
          vehicleId: (a['dues'] as Map)['vehicle_id'] as String?,
          dueDate: parseDate((a['dues'] as Map)['due_date'] as String),
          periodStart: parseDate((a['dues'] as Map)['period_start'] as String),
          amount: a['amount'] as int,
        ),
    ]..sort((a, b) => a.dueDate.compareTo(b.dueDate)),
  );

  /// The Kigali day it was received.
  DateTime get day => dateOnly(toKigali(paidAt));

  /// Money no day has taken.
  int get leftover => amount - parts.fold<int>(0, (t, p) => t + p.amount);

  /// Where [p] went. [grace] is the Day missed time after a day's end (Settings).
  PartKind kindOf(PaidPart p, Duration grace) {
    final d = day;
    if (p.vehicleId != null && p.vehicleId != vehicleId) return PartKind.arrears; // an earlier bike's day
    if (p.dueDate.isBefore(d)) {
      // The day's cutoff as an instant: its end (Kigali midnight, UTC+2) plus the grace.
      final cutoff = DateTime.utc(
        p.dueDate.year,
        p.dueDate.month,
        p.dueDate.day + 1,
      ).subtract(const Duration(hours: 2)).add(grace);
      return paidAt.isBefore(cutoff) ? PartKind.grace : PartKind.arrears;
    }
    if (p.periodStart.isAfter(d)) return PartKind.later;
    return PartKind.thatDay;
  }

  int _sum(Duration grace, Set<PartKind> kinds) =>
      parts.where((p) => kinds.contains(kindOf(p, grace))).fold<int>(0, (t, p) => t + p.amount);

  int forThatDay(Duration grace) => _sum(grace, {PartKind.thatDay});
  int forEarlierDays(Duration grace) => _sum(grace, {PartKind.grace, PartKind.arrears});
  int extra(Duration grace) => _sum(grace, {PartKind.later}) + leftover;

  /// The earlier day it counted for because it came in that day's grace window
  /// (the latest one if several), e.g. a 03:00 payment for yesterday. Null: none.
  DateTime? graceDay(Duration grace) =>
      parts.where((p) => kindOf(p, grace) == PartKind.grace).map((p) => p.dueDate).lastOrNull;

  /// "Paid Sat 5 Dec + Sun 6 Dec", "Paid Tue 24 Nov (arrears)",
  /// "Paid Sun 6 Dec · 6,000 extra → credit", "6,000 extra → credit".
  String paidText(Duration grace) {
    final arrears = [
      for (final p in parts)
        if (kindOf(p, grace) == PartKind.arrears) p.dueDate,
    ];
    final days = [
      for (final p in parts)
        if (kindOf(p, grace) case PartKind.grace || PartKind.thatDay) p.dueDate,
    ];
    final later = [
      for (final p in parts)
        if (kindOf(p, grace) == PartKind.later) p,
    ];
    final bits = <String>[];
    if (arrears.isNotEmpty || days.isNotEmpty) {
      final groups = [if (arrears.isNotEmpty) '${_dayList(arrears)} (arrears)', if (days.isNotEmpty) _dayList(days)];
      bits.add('Paid ${groups.join(' + ')}');
    }
    if (leftover > 0 || later.isNotEmpty) {
      final extraAmount = leftover + later.fold<int>(0, (t, p) => t + p.amount);
      bits.add(
        later.isEmpty
            ? '${rwf(extraAmount)} extra → credit'
            : '${rwf(extraAmount)} extra → credit, later paid ${_dayList([for (final p in later) p.dueDate])}'
                  '${leftover > 0 ? ' (${rwf(leftover)} still credit)' : ''}',
      );
    }
    if (bits.isEmpty) return 'Not applied';
    final text = bits.join(' · ');
    return text[0].toUpperCase() + text.substring(1);
  }

  /// Up to 3 days by name; more as a range with a count.
  static String _dayList(List<DateTime> days) => days.length <= 3
      ? days.map(shortDate).join(' + ')
      : '${shortDate(days.first)} to ${shortDate(days.last)} (${days.length} days)';
}

/// The page's top lines.
class DayPaymentsSummary {
  const DayPaymentsSummary({
    required this.total,
    required this.count,
    required this.forThatDay,
    required this.forEarlierDays,
    required this.extra,
  });

  final int total;
  final int count;
  final int forThatDay;
  final int forEarlierDays;
  final int extra;

  factory DayPaymentsSummary.of(List<DayPayment> payments, Duration grace) => DayPaymentsSummary(
    total: payments.fold<int>(0, (t, p) => t + p.amount),
    count: payments.length,
    forThatDay: payments.fold<int>(0, (t, p) => t + p.forThatDay(grace)),
    forEarlierDays: payments.fold<int>(0, (t, p) => t + p.forEarlierDays(grace)),
    extra: payments.fold<int>(0, (t, p) => t + p.extra(grace)),
  );
}

/// The day's payments as the page shows them: on bikes that aren't deleted
/// ([liveVehicleIds], as the Home card counts), newest first.
List<DayPayment> paymentsShown(List<DayPayment> all, Set<String> liveVehicleIds) =>
    [
      for (final p in all)
        if (liveVehicleIds.contains(p.vehicleId)) p,
    ]..sort((a, b) {
      final t = b.paidAt.compareTo(a.paidAt);
      return t != 0 ? t : b.id.compareTo(a.id);
    });

/// A row's heading, "TD 912 S · Didier", and whether he no longer drives that
/// bike ([assignment] is the payment's own, so a former driver keeps his name).
({String title, bool former}) paymentHeading(String? plate, Assignment? assignment) => (
  title: [if ((plate ?? '').isNotEmpty) plate!, if (assignment != null) assignment.driverName].join(' · '),
  former: assignment?.ended ?? false,
);

/// "Payments · Today, Sun 6 Dec" / "Payments · Sat 5 Dec".
String dayPaymentsTitle(DateTime day, DateTime today) =>
    day == today ? 'Payments · Today, ${shortDate(day)}' : 'Payments · ${shortDate(day)}';

/// "Received today: 30,000 RWF in 5 payments" / "Received on Sat 5 Dec: …".
String receivedLine(DayPaymentsSummary s, DateTime day, DateTime today) =>
    '${day == today ? 'Received today' : 'Received on ${shortDate(day)}'}: '
    '${rwf(s.total)} RWF in ${s.count} payment${s.count == 1 ? '' : 's'}';

/// "for today's days" / "for Sat 5 Dec".
String thatDayLabel(DateTime day, DateTime today) => day == today ? "for today's days" : 'for ${shortDate(day)}';

/// "2 payments waiting in Needs review" (on this phone) or "… on Aline's phone".
String? needsReviewLine(int count, {String? onPhoneOf}) => count <= 0
    ? null
    : '$count payment${count == 1 ? '' : 's'} waiting in Needs review'
          '${onPhoneOf == null ? '' : ' on $onPhoneOf\'s phone'}';
