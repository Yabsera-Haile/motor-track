// The Payments page behind Home's "Collected today". Made-up data, daily bikes
// at 6,000, Day missed time 07:00 next day. Today is Sun 6 Dec 2026 (Kigali).
//   TD 101 A  Alice   pays Sun at 18:00; 12,000 at 09:00 (6,000 extra)
//   TD 202 B  Eric    6,000 at 03:00 Sun: in Sat's grace window, counts for Sat
//   TD 912 S  Didier  left on 29 Nov; pays back Tue 24 Nov at 10:00 Sun (arrears)
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/day_payments.dart';
import 'package:motor_track/data/history.dart' show PaymentSource;
import 'package:motor_track/data/models.dart';

final sun = DateTime(2026, 12, 6);
const grace = Duration(hours: 7);

/// A Kigali wall-clock time as the instant the database sends (UTC).
DateTime kigali(int month, int day, int hour, [int minute = 0]) =>
    DateTime.utc(2026, month, day, hour, minute).subtract(const Duration(hours: 2));

PaidPart part(String vehicle, int month, int day, int amount) => PaidPart(
  vehicleId: vehicle,
  dueDate: DateTime(2026, month, day),
  periodStart: DateTime(2026, month, day),
  amount: amount,
);

DayPayment pay(
  String id,
  String vehicle,
  DateTime at,
  int amount,
  List<PaidPart> parts, {
  String? assignment,
  PaymentSource source = PaymentSource.cash,
}) => DayPayment(
  id: id,
  amount: amount,
  paidAt: at,
  source: source,
  vehicleId: vehicle,
  assignmentId: assignment,
  parts: parts,
);

final onTime = pay('p1', 'v1', kigali(12, 6, 18), 6000, [part('v1', 12, 6, 6000)], assignment: 'a-alice');
final overpaid = pay('p2', 'v1', kigali(12, 6, 9), 12000, [part('v1', 12, 6, 6000)], assignment: 'a-alice');
final afterMidnight = pay('p3', 'v2', kigali(12, 6, 3), 6000, [part('v2', 12, 5, 6000)], assignment: 'a-eric');
final payBack = pay(
  'p4',
  'v3',
  kigali(12, 6, 10),
  6000,
  [part('v3', 11, 24, 6000)],
  assignment: 'a-didier',
  source: PaymentSource.momo,
);
final day = [onTime, overpaid, afterMidnight, payBack];

final didier = Assignment(
  id: 'a-didier',
  vehicleId: 'v3',
  plate: 'TD 912 S',
  driverId: 'd-didier',
  driverName: 'Didier',
  startDate: DateTime(2026, 10, 27),
  endDate: DateTime(2026, 11, 29),
  state: AssignmentState.ended,
);
final alice = Assignment(
  id: 'a-alice',
  vehicleId: 'v1',
  plate: 'TD 101 A',
  driverId: 'd-alice',
  driverName: 'Alice',
  startDate: DateTime(2026, 11, 2),
  state: AssignmentState.current,
);

Vehicle bike(String id, String plate) => Vehicle(
  id: id,
  driverName: '',
  plate: plate,
  phone: '',
  momoUsernames: const [],
  amount: 6000,
  frequency: Frequency.daily,
  firstDueDate: null,
  restWeekdays: const [],
  startDate: DateTime(2026, 10, 1),
  isActive: true,
);

/// v_vehicle_today for a bike: [sent] = the current driver's money today,
/// [received] = every payment on the bike today (what the database sends).
VehicleToday row(String id, {required int sent, required int received}) => VehicleToday(
  vehicleId: id,
  currentKind: 'due',
  currentDueDate: sun,
  currentDue: 6000,
  currentPaid: 6000,
  sentToday: sent,
  overdue: 0,
  oldestUnpaid: null,
  credit: 0,
  lastPaidAt: null,
  receivedToday: received,
);

void main() {
  group('the summary', () {
    test('its parts add up to everything received, with an arrears payment and an overpayment', () {
      final s = DayPaymentsSummary.of(day, grace);
      expect(s.total, 30000);
      expect(s.count, 4);
      expect(s.forThatDay, 12000, reason: 'Sun from the 18:00 payment and from the 12,000');
      expect(s.forEarlierDays, 12000, reason: "Sat (grace window) and Didier's Tue 24 Nov");
      expect(s.extra, 6000, reason: 'the 12,000 left 6,000 as credit');
      expect(s.forThatDay + s.forEarlierDays + s.extra, s.total);
    });

    test("the total is Home's Collected today, a former driver's payment included", () {
      // What the database sends for these payments: TD 912 S has no current
      // driver's money today, but Didier's 6,000 came in on it.
      final vehicles = [bike('v1', 'TD 101 A'), bike('v2', 'TD 202 B'), bike('v3', 'TD 912 S')];
      final today = {
        'v1': row('v1', sent: 18000, received: 18000),
        'v2': row('v2', sent: 6000, received: 6000),
        'v3': row('v3', sent: 0, received: 6000),
      };
      final card = TodaySummary.of(vehicles, today, '20:00', sun).collected;
      final shown = paymentsShown(day, {for (final v in vehicles) v.id});
      expect(card, DayPaymentsSummary.of(shown, grace).total);
      expect(card, 30000);
    });

    test('an older server without received_today: the card falls back to sent_today', () {
      final r = VehicleToday.fromRow({
        'vehicle_id': 'v1',
        'current_kind': 'due',
        'current_due_date': '2026-12-06',
        'current_due': 6000,
        'current_paid': 0,
        'sent_today': 4000,
        'overdue': 0,
        'oldest_unpaid': null,
        'credit': 0,
        'last_paid_at': null,
      });
      expect(r.receivedToday, 4000);
    });

    test("payments on a deleted bike aren't listed (nor counted on Home)", () {
      final shown = paymentsShown(day, {'v1', 'v2'});
      expect(shown.map((p) => p.id), ['p1', 'p2', 'p3']);
      expect(DayPaymentsSummary.of(shown, grace).total, 24000);
    });

    test('newest first', () {
      expect(paymentsShown(day, {'v1', 'v2', 'v3'}).map((p) => p.id), ['p1', 'p4', 'p2', 'p3']);
    });

    test('the lines read as asked', () {
      final s = DayPaymentsSummary.of(day, grace);
      expect(receivedLine(s, sun, sun), 'Received today: 30,000 RWF in 4 payments');
      expect(thatDayLabel(sun, sun), "for today's days");
      expect(dayPaymentsTitle(sun, sun), 'Payments · Today, Sun 6 Dec');
      final sat = DateTime(2026, 12, 5);
      expect(dayPaymentsTitle(sat, sun), 'Payments · Sat 5 Dec');
      expect(
        receivedLine(DayPaymentsSummary.of(const [], grace), sat, sun),
        'Received on Sat 5 Dec: 0 RWF in 0 payments',
      );
      expect(thatDayLabel(sat, sun), 'for Sat 5 Dec');
    });
  });

  group('each row', () {
    test('a payment after midnight shows on the day it came, labelled for yesterday', () {
      expect(afterMidnight.day, sun, reason: 'listed under Sun, the day it was received');
      expect(afterMidnight.graceDay(grace), DateTime(2026, 12, 5));
      expect(afterMidnight.paidText(grace), 'Paid Sat 5 Dec');
      expect(afterMidnight.forEarlierDays(grace), 6000);
    });

    test('the same payment after the Day missed time is arrears, not "for yesterday"', () {
      final late = pay('p5', 'v2', kigali(12, 6, 8), 6000, [part('v2', 12, 5, 6000)]);
      expect(late.graceDay(grace), isNull);
      expect(late.paidText(grace), 'Paid Sat 5 Dec (arrears)');
      // With the Day missed time at midnight there is no grace window at all.
      expect(afterMidnight.graceDay(Duration.zero), isNull);
    });

    test('what it paid', () {
      expect(onTime.paidText(grace), 'Paid Sun 6 Dec');
      expect(overpaid.paidText(grace), 'Paid Sun 6 Dec · 6,000 extra → credit');
      expect(payBack.paidText(grace), 'Paid Tue 24 Nov (arrears)');
      final both = pay('p6', 'v1', kigali(12, 6, 3), 12000, [part('v1', 12, 5, 6000), part('v1', 12, 6, 6000)]);
      expect(both.paidText(grace), 'Paid Sat 5 Dec + Sun 6 Dec');
      expect(pay('p7', 'v1', kigali(12, 6, 12), 6000, const []).paidText(grace), '6,000 extra → credit');
    });

    test('an earlier day seen later: money later days took was extra that day', () {
      // Sat 5 Dec: 12,000 paid Sat, and Sun took the other 6,000 when its due was made.
      final sat = pay('p8', 'v1', kigali(12, 5, 18), 12000, [part('v1', 12, 5, 6000), part('v1', 12, 6, 6000)]);
      expect(sat.forThatDay(grace), 6000);
      expect(sat.extra(grace), 6000);
      expect(sat.paidText(grace), 'Paid Sat 5 Dec · 6,000 extra → credit, later paid Sun 6 Dec');
    });

    test("a former driver's payment keeps his name, with the former tag", () {
      expect(paymentHeading('TD 912 S', didier), (title: 'TD 912 S · Didier', former: true));
      expect(paymentHeading('TD 101 A', alice), (title: 'TD 101 A · Alice', former: false));
    });

    test('a week-long due counts for the day received when its week includes it', () {
      final weekly = PaidPart(
        vehicleId: 'v1',
        dueDate: DateTime(2026, 12, 12),
        periodStart: DateTime(2026, 12, 6),
        amount: 42000,
      );
      final p = pay('p9', 'v1', kigali(12, 6, 9), 42000, [weekly]);
      expect(p.forThatDay(grace), 42000);
    });
  });

  test('Needs review line', () {
    expect(needsReviewLine(0), isNull);
    expect(needsReviewLine(2), '2 payments waiting in Needs review');
    expect(needsReviewLine(1, onPhoneOf: 'Aline'), "1 payment waiting in Needs review on Aline's phone");
  });
}
