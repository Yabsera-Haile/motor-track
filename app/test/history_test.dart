import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/history.dart';
import 'package:motor_track/data/models.dart';

final today = DateTime(2026, 11, 3);

final patrick = Vehicle(
  id: 'v',
  driverName: 'Patrick Uwimana',
  plate: 'RD 907 F',
  phone: '0782412390',
  momoUsernames: const ['Patrick UWIMANA'],
  amount: 6000,
  frequency: Frequency.daily,
  firstDueDate: null,
  restWeekdays: const [7],
  startDate: DateTime(2026, 10, 1),
  isActive: true,
);

DueRow due(DateTime d, DueStatus s, {int paid = 0, int sent = 0, int amount = 6000, String kind = 'due'}) =>
    DueRow(id: 'd${d.day}', dueDate: d, kind: kind, amountDue: amount, amountPaid: paid, status: s, sentInPeriod: sent);

PaymentRow payment(int amount, DateTime paidAtUtc, List<(DateTime, int)> covers) =>
    PaymentRow(id: 'p$amount', amount: amount, paidAt: paidAtUtc, source: PaymentSource.momo, covers: covers);

void main() {
  test('calendar shows five Monday-first weeks ending this week', () {
    final days = calendarDays(today);
    expect(days.length, 35);
    expect(days.first, DateTime(2026, 10, 5));
    expect(days.last, DateTime(2026, 11, 8));
    expect(days.first.weekday, DateTime.monday);
  });

  group('a payment fills the closest day first', () {
    // Today is Tue 3 Nov; Mon 2 Nov is unpaid, and so are Fri 30 and Sat 31 Oct.
    final open = [
      due(DateTime(2026, 10, 30), DueStatus.missed),
      due(DateTime(2026, 10, 31), DueStatus.missed),
      due(DateTime(2026, 11, 2), DueStatus.open),
      due(DateTime(2026, 11, 3), DueStatus.open),
    ];
    // Every open day in the order money reaches it; 0 means it stays open.
    List<(int, int)> days(PaymentPreview p) => [for (final l in p.lines) (l.$1.dueDate.day, l.$2)];

    test('in the evening: today, then the newest unpaid days', () {
      final p = previewPayment(open, 15000, paidAt: DateTime(2026, 11, 3, 20));
      expect(days(p), [(3, 6000), (2, 6000), (31, 3000), (30, 0)]);
      expect(p.credit, 0);
    });

    test('before the Day missed time: yesterday, then today', () {
      final p = previewPayment(open, 9000, paidAt: DateTime(2026, 11, 3, 3), grace: const Duration(hours: 7));
      expect(days(p), [(2, 6000), (3, 3000), (31, 0), (30, 0)]);
    });

    test('with the Day missed time at midnight there is no grace window', () {
      final p = previewPayment(open, 9000, paidAt: DateTime(2026, 11, 3, 3), grace: Duration.zero);
      expect(days(p), [(3, 6000), (2, 3000), (31, 0), (30, 0)]);
    });

    test('a day picked by the team comes first', () {
      final p = previewPayment(open, 6000, paidAt: DateTime(2026, 11, 3, 20), forDate: DateTime(2026, 10, 30));
      expect(days(p), [(30, 6000), (3, 0), (2, 0), (31, 0)]);
    });

    test('what is left after every unpaid day is credit', () {
      expect(previewPayment(open, 27000, paidAt: DateTime(2026, 11, 3, 20)).credit, 3000);
    });

    test('Count for arrears: all arrears oldest first, then today, then credit', () {
      // At 20:00 Fri 30, Sat 31 and Mon 2 are all arrears (their 07:00 has passed).
      final p = previewPayment(open, 12000, paidAt: DateTime(2026, 11, 3, 20), forArrears: true);
      expect(days(p), [(30, 6000), (31, 6000), (2, 0), (3, 0)]);
      final all = previewPayment(open, 30000, paidAt: DateTime(2026, 11, 3, 20), forArrears: true);
      expect(days(all), [(30, 6000), (31, 6000), (2, 6000), (3, 6000)]);
      expect(all.credit, 6000);
    });

    test('Count for arrears skips yesterday while it is still in its grace window', () {
      // 03:00 on Tue: Mon is not arrears until 07:00, so only Fri 30 and Sat 31 jump the queue.
      final p = previewPayment(open, 12000, paidAt: DateTime(2026, 11, 3, 3), forArrears: true);
      expect(days(p), [(30, 6000), (31, 6000), (2, 0), (3, 0)]);
    });

    test('a picked day wins over Count for arrears', () {
      final p = previewPayment(
        open,
        6000,
        paidAt: DateTime(2026, 11, 3, 20),
        forArrears: true,
        forDate: DateTime(2026, 10, 31),
      );
      expect(days(p).first, (31, 6000));
    });
  });

  group('the days Count for arrears offers', () {
    // Sent Tue 3 Nov 20:00; Day missed time 14:00 the next day.
    const grace = Duration(hours: 14);
    final dues = [
      due(DateTime(2026, 10, 30), DueStatus.missed),
      due(DateTime(2026, 10, 31), DueStatus.late, paid: 6000),
      due(DateTime(2026, 11, 1), DueStatus.late, paid: 6000),
      due(DateTime(2026, 11, 2), DueStatus.missed),
      due(DateTime(2026, 11, 3), DueStatus.open),
    ];

    test('unpaid days whose 14:00 had passed, and days this payment pays; oldest first', () {
      // Sun 1 Nov was paid by this very payment, so it can still be chosen.
      final p = payment(6000, DateTime.utc(2026, 11, 3, 18), [(DateTime(2026, 11, 1), 6000)]);
      expect(arrearsDays(p, dues, paidAtKigali: DateTime(2026, 11, 3, 20), grace: grace), [
        DateTime(2026, 10, 30),
        DateTime(2026, 11, 1),
        DateTime(2026, 11, 2),
      ]);
    });

    test('not yesterday before its Day missed time, nor the day it was sent', () {
      final p = payment(6000, DateTime.utc(2026, 11, 3, 8), const []);
      expect(arrearsDays(p, dues, paidAtKigali: DateTime(2026, 11, 3, 10), grace: grace), [DateTime(2026, 10, 30)]);
    });

    test('exactly 14:00:00 already counts as arrears', () {
      final p = payment(6000, DateTime.utc(2026, 11, 3, 12), const []);
      expect(arrearsDays(p, dues, paidAtKigali: DateTime(2026, 11, 3, 14), grace: grace), [
        DateTime(2026, 10, 30),
        DateTime(2026, 11, 2),
      ]);
    });
  });

  test('cover text names the days a payment paid', () {
    final p = payment(12000, DateTime.utc(2026, 11, 2, 16, 44), [
      (DateTime(2026, 10, 30), 6000),
      (DateTime(2026, 10, 31), 6000),
    ]);
    expect(p.coverText, 'Paid Fri 30 Oct + Sat 31 Oct');
    final ahead = payment(12000, DateTime.utc(2026, 11, 1, 16, 20), [(DateTime(2026, 11, 1), 6000)]);
    expect(ahead.coverText, 'Paid Sun 1 Nov · 6,000 credit');
  });

  test('explains a late day and which payment covered it', () {
    final day = DateTime(2026, 10, 30);
    // 03:00 on Sat 31: after Friday's 20:00 deadline, before its Day missed time (07:00).
    final p = payment(12000, DateTime.utc(2026, 10, 31, 1, 0), [(day, 6000), (DateTime(2026, 10, 31), 6000)]);
    final (title, text) = describeDay(
      day,
      due(day, DueStatus.late, paid: 6000),
      [p],
      patrick,
      today: today,
      deadline: '20:00',
    );
    expect(title, 'Fri 30 Oct · Paid late');
    expect(
      text,
      'After the 20:00 deadline, before 07:00 next day. Nothing was sent that day. Covered by the 12,000 sent Sat 31 Oct at 03:00.',
    );
  });

  test('explains a missed day that was paid in full later', () {
    final day = DateTime(2026, 10, 30);
    final cleared = DueRow(
      id: 'd30',
      dueDate: day,
      kind: 'due',
      amountDue: 6000,
      amountPaid: 6000,
      status: DueStatus.missed,
      sentInPeriod: 0,
      arrearsClearedAt: DateTime.utc(2026, 11, 2, 16, 44),
    );
    final (title, text) = describeDay(day, cleared, const [], patrick, today: today, deadline: '20:00');
    expect(title, 'Fri 30 Oct · Missed · paid Mon 2 Nov 18:44');
    expect(text, 'Nothing reached this day by 07:00 next day, so it went into arrears; it was paid in full later.');
    expect(calendarCell(day, cleared, patrick, today), DayCell.missPaid, reason: 'a red outline, not solid red');
  });

  test('a missed day still owed stays solid red', () {
    final day = DateTime(2026, 10, 30);
    expect(calendarCell(day, due(day, DueStatus.missed), patrick, today), DayCell.miss);
  });

  test('explains an unpaid day whose money went to other days', () {
    final day = DateTime(2026, 11, 2);
    final (title, text) = describeDay(
      day,
      due(day, DueStatus.missed, sent: 12000),
      const [],
      patrick,
      today: today,
      deadline: '20:00',
    );
    expect(title, 'Mon 2 Nov · Missed');
    expect(
      text,
      'Nothing reached this day by 07:00 next day. 6,000 RWF still owed. The 12,000 sent that day went to other days.',
    );
  });

  test('explains yesterday while it can still be paid first', () {
    final day = DateTime(2026, 11, 2);
    final (title, text) = describeDay(
      day,
      due(day, DueStatus.open),
      const [],
      patrick,
      today: today,
      deadline: '20:00',
      cutoff: '07:00 next day',
    );
    expect(title, 'Mon 2 Nov · Still open');
    expect(text, 'Nothing received yet. Money sent until 07:00 next day goes to this day first.');
  });

  test('future days and rest days', () {
    expect(
      describeDay(DateTime(2026, 11, 5), null, const [], patrick, today: today, deadline: '20:00').$2,
      '6,000 RWF due by 20:00.',
    );
    expect(calendarCell(DateTime(2026, 11, 8), null, patrick, today), DayCell.rest, reason: 'Sundays are rest days');
    expect(calendarCell(DateTime(2026, 11, 5), null, patrick, today), DayCell.future);
    expect(calendarCell(DateTime(2026, 9, 30), null, patrick, today), DayCell.none, reason: 'before the start date');
  });
}
