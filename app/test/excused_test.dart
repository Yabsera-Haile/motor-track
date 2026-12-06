import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/excuses.dart';
import 'package:motor_track/data/history.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/report.dart';
import 'package:motor_track/ui/excuse_sheet.dart';

final bike = Vehicle(
  id: 'v',
  driverName: 'Eric Nsengiyumva',
  plate: 'RD 202 B',
  phone: '+250788000318',
  momoUsernames: const ['Eric NSENGIYUMVA'],
  amount: 6000,
  frequency: Frequency.daily,
  firstDueDate: null,
  restWeekdays: const [7],
  startDate: DateTime(2026, 10, 1),
  isActive: true,
);

final day = DateTime(2026, 11, 18); // Wed

VehicleToday excusedToday({String reason = 'sick', String kind = 'forgiven', int overdue = 0, DateTime? oldest}) =>
    VehicleToday(
      vehicleId: 'v',
      currentKind: 'excused',
      currentDueDate: day,
      currentDue: 0,
      currentPaid: 0,
      sentToday: 0,
      overdue: overdue,
      oldestUnpaid: oldest,
      credit: 0,
      lastPaidAt: null,
      currentExcuseReason: reason,
      currentExcuseKind: kind,
    );

ExcusedDay excuse(DateTime d, {ExcuseKind kind = ExcuseKind.forgiven, String? note, DateTime? undoneAt}) => ExcusedDay(
  id: 'e${d.day}',
  vehicleId: 'v',
  day: d,
  kind: kind,
  reason: ExcuseReason.bikeRepair,
  note: note,
  excusedBy: 'm1',
  createdAt: DateTime.utc(2026, 11, 18, 13, 2), // 15:02 in Kigali
  undoneAt: undoneAt,
  undoneBy: undoneAt == null ? null : 'm1',
);

String name(String? id) => id == 'm1' ? 'Aline' : 'someone';

void main() {
  test('the database status "excused" is read as excused (older phones see a rest day)', () {
    expect(dueStatusFromDb('excused'), DueStatus.excused);
    expect(dueStatusFromDb('something new'), DueStatus.rest);
  });

  group('the card', () {
    CardState describe(VehicleToday t) => describeCard(
      bike,
      t,
      deadline: '20:00',
      today: day,
      now: DateTime(2026, 11, 18, 21),
      grace: const Duration(hours: 14),
    );

    test('shows "Excused · <reason>" and owes nothing, even after the deadline', () {
      final s = describe(excusedToday(reason: 'family_emergency'));
      expect(s.kind, CardKind.excused);
      expect('${s.label} · ${s.detail}', 'Excused · Family emergency');
      expect(s.note, 'Nothing owed today');
      expect(s.tone, Tone.mute, reason: 'never red, even at 21:00');
      expect(isNotPaidYet(bike, s.kind), isFalse, reason: 'not on the Not paid list');
    });

    test('a postponed day says it is owed at the end of the plan', () {
      expect(describe(excusedToday(kind: 'postponed')).note, 'Postponed: owed at the end of the ownership plan');
    });

    test('older arrears still show', () {
      final s = describe(excusedToday(overdue: 6000, oldest: DateTime(2026, 11, 16)));
      expect(s.note, 'Also owes 6,000 from Mon 16 Nov');
      expect(s.noteTone, Tone.bad);
    });

    test('excused days do not count as expected today', () {
      final summary = TodaySummary.of([bike], {'v': excusedToday()}, '20:00', day);
      expect(summary.notYetCount, 0);
    });
  });

  group('the calendar', () {
    final excusedDue = DueRow(
      id: 'd',
      dueDate: day,
      kind: 'excused',
      amountDue: 0,
      amountPaid: 0,
      status: DueStatus.excused,
      sentInPeriod: 0,
      excuseId: 'e18',
      excuseKind: ExcuseKind.forgiven,
      excuseReason: ExcuseReason.bikeRepair,
      excuseNote: 'Chain broke',
    );

    test('an excused day, past or future, gets its own square', () {
      expect(calendarCell(day, excusedDue, bike, day), DayCell.excused);
      final friday = DateTime(2026, 11, 20);
      expect(calendarCell(friday, null, bike, day, excused: excuse(friday)), DayCell.excused, reason: 'no due yet');
      expect(calendarCell(friday, null, bike, day), DayCell.future);
      expect(
        calendarCell(friday, null, bike, day, excused: excuse(friday, undoneAt: DateTime.utc(2026, 11, 18))),
        DayCell.future,
        reason: 'an undone excuse is ignored',
      );
    });

    test('tapping it says why, who and when', () {
      final (title, text) = describeDay(
        day,
        excusedDue,
        const [],
        bike,
        today: day,
        deadline: '20:00',
        excused: excuse(day),
        memberName: name,
      );
      expect(title, 'Wed 18 Nov · Excused · Bike repair');
      expect(text, 'Owes nothing. "Chain broke" Excused by Aline on Wed 18 Nov.');
    });

    test('a postponed future day', () {
      final friday = DateTime(2026, 11, 20);
      final (title, text) = describeDay(
        friday,
        null,
        const [],
        bike,
        today: day,
        deadline: '20:00',
        excused: excuse(friday, kind: ExcuseKind.postponed),
      );
      expect(title, 'Fri 20 Nov · Excused · Bike repair · postponed');
      expect(text, 'Owes nothing today; still owed at the end of the ownership plan.');
    });
  });

  group('the log', () {
    test('who, when and why; undone ones say so', () {
      expect(excuseLogLine(excuse(day, note: 'Chain broke'), name), 'By Aline, Wed 18 Nov 15:02 · "Chain broke"');
      expect(
        excuseLogLine(excuse(day, undoneAt: DateTime.utc(2026, 11, 19, 7, 10)), name),
        'By Aline, Wed 18 Nov 15:02 · Undone by Aline, Thu 19 Nov 09:10',
      );
    });

    test('what the database answered', () {
      expect(
        excuseResultText({'status': 'ok', 'excused': 3, 'skipped': 1}, 'RD 202 B'),
        '3 days excused for RD 202 B. 1 skipped (rest days, before the start, or already excused).',
      );
      expect(excuseResultText({'status': 'ok', 'excused': 1, 'skipped': 0}, 'RD 202 B'), '1 day excused for RD 202 B.');
      expect(excuseResultText({'status': 'not_owner'}, 'RD 202 B'), 'Only the owner can excuse days.');
      expect(excuseResultText({'status': 'not_on_plan'}, 'RD 202 B'), contains('ownership plan'));
    });
  });

  group('reports', () {
    final v = ReportVehicle(id: 'v', plate: 'RD 202 B', driverName: 'Eric', startDate: DateTime(2026, 11, 1));
    ReportDue due(int d, DueStatus s, {String? kind, int amount = 6000, int paid = 0}) => ReportDue(
      vehicleId: 'v',
      day: DateTime(2026, 11, d),
      amountDue: s == DueStatus.excused ? 0 : amount,
      status: s,
      paidByCutoff: paid,
      amountPaid: paid,
      excuseKind: kind,
    );
    final data = ReportData(
      vehicles: [v],
      dues: [
        due(16, DueStatus.onTime, paid: 6000),
        due(17, DueStatus.excused, kind: 'forgiven'),
        due(18, DueStatus.excused, kind: 'postponed'),
        due(19, DueStatus.excused, kind: 'forgiven'),
        due(20, DueStatus.missed),
      ],
      payments: [ReportPayment(vehicleId: 'v', amount: 6000, day: DateTime(2026, 11, 16))],
      deposits: const [],
    );
    final r = CollectionsReport.build(
      data,
      ReportPeriod.custom(DateTime(2026, 11, 16), DateTime(2026, 11, 20), DateTime(2026, 11, 21)),
    );

    test('forgiven and postponed excused days are counted apart', () {
      expect([r.forgiven, r.postponed], [2, 1]);
    });

    test('a postponed day owes nothing and is never missed, but is still counted as postponed', () {
      final postponed = data.dues.singleWhere((d) => d.day.day == 18);
      expect(postponed.amountDue, 0);
      expect(postponed.missed, isFalse);
      expect(postponed.isPostponed, isTrue);
      expect(r.expected, 12000, reason: 'only the 16th and the 20th are expected');
      expect(r.missed, 1, reason: 'only the 20th');
    });
  });
}
