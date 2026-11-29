import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/owner_reports.dart';

// The two weeks of reports.test.sql (one bike), as owner_report() returns them, plus a second bike.
Map<String, dynamic> row(String id, String plate, String start, String end, Map<String, dynamic> m) => {
  'vehicle_id': id,
  'plate': plate,
  'driver_name': 'Driver $plate',
  'is_active': true,
  'period_start': start,
  'period_end': end,
  ...m,
};

final rows = [
  PeriodRow.fromJson(row('a', 'RT 1', '2026-11-02', '2026-11-08', {
    'days_due': 5, 'on_time': 2, 'late': 1, 'partial': 1, 'missed': 1, 'still_open': 0, 'expected': 30000,
    'collected': 21000, 'arrears_added_days': 2, 'arrears_added_amount': 9000, 'arrears_paid_days': 0,
    'arrears_paid_amount': 0, 'arrears_end_amount': 9000, 'arrears_end_days': 2, 'arrears_oldest_day': '2026-11-04',
    'arrears_oldest_age_days': 5, 'avg_days_to_clear': null, 'on_time_streak': 1, 'forgiven_days': 1,
    'postponed_days': 0, 'forgiven_amount': 6000,
  })),
  PeriodRow.fromJson(row('a', 'RT 1', '2026-11-09', '2026-11-15', {
    'days_due': 2, 'on_time': 1, 'still_open': 1, 'expected': 12000, 'collected': 15000, 'arrears_paid_days': 2,
    'arrears_paid_amount': 9000, 'arrears_end_amount': 0, 'avg_days_to_clear': 3.7, 'on_time_streak': 2,
  })),
  PeriodRow.fromJson(row('b', 'RT 2', '2026-11-02', '2026-11-08', {
    'days_due': 6, 'on_time': 6, 'expected': 36000, 'collected': 36000, 'on_time_streak': 6,
  })),
  PeriodRow.fromJson(row('b', 'RT 2', '2026-11-09', '2026-11-15', {
    'days_due': 2, 'on_time': 1, 'missed': 1, 'expected': 12000, 'collected': 6000, 'arrears_added_days': 1,
    'arrears_added_amount': 6000, 'arrears_end_amount': 6000, 'arrears_end_days': 1, 'arrears_oldest_day': '2026-11-10',
    'arrears_oldest_age_days': 1, 'on_time_streak': 0,
  })),
];

void main() {
  test('a row reads every measure', () {
    final w1 = rows.first;
    expect([w1.daysDue, w1.onTime, w1.late, w1.partial, w1.missed, w1.settled], [5, 2, 1, 1, 1, 5]);
    expect([w1.arrearsAddedDays, w1.arrearsAddedAmount, w1.arrearsEndAmount, w1.arrearsOldestAgeDays], [2, 9000, 9000, 5]);
    expect(w1.arrearsOldestDay, DateTime(2026, 11, 4));
    expect([w1.forgivenDays, w1.postponedDays, w1.forgivenAmount], [1, 0, 6000]);
    expect(rows[1].avgDaysToClear, 3.7);
    expect(rows[1].settled, 1, reason: 'a day still open is not settled');
  });

  test('the fleet week over week adds the bikes up', () {
    final fleet = fleetByPeriod(rows);
    expect(fleet.map((p) => p.start), [DateTime(2026, 11, 2), DateTime(2026, 11, 9)]);
    expect([fleet[0].collected, fleet[0].expected, fleet[0].collectionPct], [57000, 66000, 86]);
    expect([fleet[0].arrearsEnd, fleet[1].arrearsEnd], [9000, 6000], reason: 'total arrears at each week\'s end');
    expect([fleet[1].arrearsAdded, fleet[1].arrearsPaid], [6000, 9000]);
    expect(fleet[0].onTimePct, 73, reason: '8 of 11 settled days on time');
  });

  test('drivers are ranked by on-time rate over the whole range', () {
    final ranked = rankDrivers(rows);
    expect(ranked.map((d) => d.plate), ['RT 2', 'RT 1']);
    expect(ranked.map((d) => d.onTimePct), [88, 50], reason: '7 of 8, and 3 of 6');
    expect(ranked.map((d) => d.onTimeStreak), [0, 2], reason: 'the streak at the end of the range');
    expect(ranked.last.forgivenAmount, 6000);
  });

  test('ties: fewer missed days first, then the plate; the lowest rate last', () {
    PeriodRow r(String id, int onTime, int missed) => PeriodRow(
      vehicleId: id,
      plate: id,
      driverName: id,
      isActive: true,
      start: DateTime(2026, 11, 2),
      end: DateTime(2026, 11, 8),
      onTime: onTime,
      missed: missed,
      late: 4 - onTime - missed,
    );
    expect(rankDrivers([r('C', 2, 1), r('B', 2, 0), r('A', 2, 0), r('Z', 0, 0)]).map((d) => d.plate),
        ['A', 'B', 'C', 'Z']);
  });

  test('arrears: who owes most first, then the oldest debt', () {
    ArrearsRow a(String plate, int owed, int? age) => ArrearsRow(
      vehicleId: plate,
      plate: plate,
      driverName: plate,
      phone: '',
      isActive: true,
      owed: owed,
      oldestAgeDays: age,
    );
    expect(sortArrears([a('A', 0, null), a('B', 6000, 2), a('C', 6000, 9), a('D', 12000, 1)]).map((r) => r.plate),
        ['D', 'C', 'B', 'A']);
    final j = ArrearsRow.fromJson({
      'vehicle_id': 'v', 'plate': 'RT 1', 'driver_name': 'Eric', 'phone': '+250788000318', 'is_active': true,
      'owed': 6000, 'days_owed': 1, 'oldest_day': '2026-11-10', 'oldest_age_days': 1, 'paid_back': 9000, 'days_cleared': 2,
    });
    expect([j.owed, j.daysOwed, j.oldestAgeDays, j.paidBack, j.daysCleared], [6000, 1, 1, 9000, 2]);
  });

  test('ledger days read their outcome', () {
    expect(LedgerDay.fromJson({'day': '2026-11-05', 'outcome': 'missed'}).outcome, DueStatus.missed);
    expect(LedgerDay.fromJson({'day': '2026-11-07', 'outcome': 'excused'}).outcome, DueStatus.excused);
    expect(LedgerDay.fromJson({'day': '2026-11-05', 'outcome': 'missed', 'arrears_cleared_at': '2026-11-09T16:00:00Z'}).paidLater,
        isTrue, reason: 'missed, then paid off: counts as arrears paid off');
  });
}
