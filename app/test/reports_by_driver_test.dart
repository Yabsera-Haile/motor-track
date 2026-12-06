// Reports split each bike by the drivers who drove it in the period.
// Made-up data: TD 912 S had Didier 27 Oct – 29 Nov, nobody 30 Nov – 6 Dec,
// and Alice from Mon 7 Dec. Today is Sun 6 Dec 2026. TD 500 A had one driver ever.
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/manager.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/owner_reports.dart';
import 'package:motor_track/data/report.dart';
import 'package:motor_track/data/spells.dart';

final today = DateTime(2026, 12, 6);

final didier = Assignment(
  id: 'a-didier',
  vehicleId: 'v1',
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
  plate: 'TD 912 S',
  driverId: 'd-alice',
  driverName: 'Alice',
  startDate: DateTime(2026, 12, 7),
  state: AssignmentState.upcoming,
);
final eric = Assignment(
  id: 'a-eric',
  vehicleId: 'v2',
  plate: 'TD 500 A',
  driverId: 'd-eric',
  driverName: 'Eric',
  startDate: DateTime(2026, 10, 1),
  state: AssignmentState.current,
);

ReportData data() {
  final dues = <ReportDue>[];
  final payments = <ReportPayment>[];
  // Didier: 6,000 a day, 27 Oct – 29 Nov; pays each day except 24 Nov, paid late on 10 Nov.
  for (var d = DateTime(2026, 10, 27); !d.isAfter(DateTime(2026, 11, 29)); d = d.add(const Duration(days: 1))) {
    final status = d == DateTime(2026, 11, 24)
        ? DueStatus.missed
        : d == DateTime(2026, 11, 10)
        ? DueStatus.late
        : DueStatus.onTime;
    dues.add(
      ReportDue(
        vehicleId: 'v1',
        assignmentId: 'a-didier',
        day: d,
        amountDue: 6000,
        amountPaid: status == DueStatus.missed ? 0 : 6000,
        status: status,
      ),
    );
    if (status != DueStatus.missed) {
      payments.add(ReportPayment(vehicleId: 'v1', assignmentId: 'a-didier', amount: 6000, day: d));
    }
  }
  // Eric: every day from 1 Oct, always on time.
  for (var d = DateTime(2026, 10, 1); !d.isAfter(today); d = d.add(const Duration(days: 1))) {
    dues.add(
      ReportDue(
        vehicleId: 'v2',
        assignmentId: 'a-eric',
        day: d,
        amountDue: 6000,
        amountPaid: 6000,
        status: DueStatus.onTime,
      ),
    );
    payments.add(ReportPayment(vehicleId: 'v2', assignmentId: 'a-eric', amount: 6000, day: d));
  }
  return ReportData(
    vehicles: [
      ReportVehicle(id: 'v1', plate: 'TD 912 S', driverName: 'Alice', startDate: DateTime(2026, 12, 7)),
      ReportVehicle(id: 'v2', plate: 'TD 500 A', driverName: 'Eric', startDate: DateTime(2026, 10, 1)),
    ],
    dues: dues,
    payments: payments,
    deposits: const [],
  );
}

final lastThreeMonths = ReportPeriod.custom(DateTime(2026, 9, 7), today, today);
final november = ReportPeriod.month(2026, 11, today);

CollectionsReport build(ReportPeriod p, {ReportData? d}) =>
    CollectionsReport.build(d ?? data(), p, assignments: [didier, alice, eric], today: today);

void main() {
  group('collections report (owner phone)', () {
    test('last 3 months: two rows, the former driver with his days, the current one with none yet', () {
      final bike = build(lastThreeMonths).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(bike.header.title, 'TD 912 S');
      expect(bike.header.line, '2 drivers in this period');
      expect(bike.drivers.map((d) => d.spell.driverName), ['Alice', 'Didier']);
      final a = bike.drivers[0], d = bike.drivers[1];
      expect(
        [a.spell.tag, a.spell.datesText(today), a.expected, a.collected],
        ['current', 'Starts 7 Dec · no days yet', 0, 0],
      );
      expect([d.spell.tag, d.spell.datesText(today)], ['former', '27 Oct – 29 Nov']);
      expect([d.collected, d.expected, d.missed, d.late, d.onTime], [33 * 6000, 34 * 6000, 1, 1, 32]);
      expect([d.onTimePct, d.latePct, d.missedPct], [94, 3, 3]);
    });

    test('November only: one driver, the former one, and who drives it now', () {
      final bike = build(november).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(bike.drivers.length, 1);
      expect(bike.header.title, 'TD 912 S · Didier');
      expect(bike.header.tag, 'former');
      expect(bike.header.line, 'Drove 27 Oct – 29 Nov · now Alice');
    });

    test('a bike with one driver ever looks as before', () {
      for (final p in [lastThreeMonths, november]) {
        final bike = build(p).rows.firstWhere((r) => r.vehicle.id == 'v2');
        expect(bike.header.title, 'TD 500 A · Eric');
        expect(bike.header.tag, isNull);
        expect(bike.header.line, isNull);
      }
    });

    test('a bike\'s Collected and expected are the sum of its driver rows, for every period', () {
      final periods = [
        lastThreeMonths,
        november,
        ReportPeriod.month(2026, 10, today),
        ReportPeriod.month(2026, 12, today),
        ReportPeriod.thisWeek(today),
        ReportPeriod.custom(DateTime(2026, 11, 20), DateTime(2026, 12, 3), today),
      ];
      for (final p in periods) {
        for (final r in build(p).rows) {
          if (r.drivers.isEmpty) continue;
          expect(r.collected, r.drivers.fold(0, (t, d) => t + d.collected), reason: '${r.vehicle.plate} ${p.from}');
          expect(r.expected, r.drivers.fold(0, (t, d) => t + d.expected), reason: '${r.vehicle.plate} ${p.from}');
        }
      }
    });

    test('a former driver paying back after he left is listed, so the sum still holds', () {
      final d = data();
      final withPayback = ReportData(
        vehicles: d.vehicles,
        dues: d.dues,
        payments: [
          ...d.payments,
          ReportPayment(vehicleId: 'v1', assignmentId: 'a-didier', amount: 6000, day: DateTime(2026, 12, 2)),
        ],
        deposits: const [],
      );
      final bike = build(
        ReportPeriod.month(2026, 12, today),
        d: withPayback,
      ).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(bike.drivers.map((x) => (x.spell.driverName, x.spell.datesText(today))), [
        ('Alice', 'Starts 7 Dec · no days yet'),
        ('Didier', 'No days in this period'),
      ]);
      expect(bike.collected, 0, reason: 'no days were owed in December yet');
      expect(bike.received, 6000);
      expect(bike.drivers.fold(0, (t, x) => t + x.received), 6000);
    });

    test('between two drivers the bike stays listed, with the next driver who has no days yet', () {
      final r = build(ReportPeriod.custom(DateTime(2026, 12, 1), today, today));
      final bike = r.rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(bike.drivers.map((x) => x.spell.datesText(today)), ['Starts 7 Dec · no days yet']);
    });

    test('an unpaid day keeps the bike and the driver under 100%, even with money sent for earlier days', () {
      // Didier owes 24 Nov; in November he also sends 12,000 for two October days.
      final d = data();
      final withOld = ReportData(
        vehicles: d.vehicles,
        dues: d.dues,
        payments: [
          ...d.payments,
          ReportPayment(vehicleId: 'v1', assignmentId: 'a-didier', amount: 12000, day: DateTime(2026, 11, 26)),
        ],
        deposits: const [],
      );
      final bike = build(november, d: withOld).rows.firstWhere((r) => r.vehicle.id == 'v1');
      final didier = bike.drivers.single;
      expect([bike.collected, bike.expected], [28 * 6000, 29 * 6000]);
      expect(bike.rate, lessThan(100));
      expect(didier.rate, lessThan(100));
      expect(didier.collected, 28 * 6000, reason: 'the 12,000 for October is not November money');
      expect(didier.received, 28 * 6000 + 12000);
    });

    test('without driver data (older server) a bike keeps its old label', () {
      final r = CollectionsReport.build(data(), november).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(r.drivers, isEmpty);
      expect(r.header.title, 'TD 912 S · Alice');
    });
  });

  group('manager report (manager phone and website)', () {
    Map<String, dynamic> spell(
      String id,
      String name,
      String start,
      String? end,
      String? from,
      String? to,
      String state, {
      int days = 0,
      int? collection,
      int? onTime,
      int? late,
      int? missed,
    }) => {
      'assignment_id': id,
      'driver_id': 'd-$id',
      'name': name,
      'start_date': start,
      'end_date': end,
      'shown_from': from,
      'shown_to': to,
      'state': state,
      'days': days,
      'collection_pct': collection,
      'on_time_pct': onTime,
      'late_pct': late,
      'partial_pct': 0,
      'missed_pct': missed,
    };

    test('last 3 months: per-driver rows, the bike\'s Collected on top, stacked bars', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v1',
        'plate': 'TD 912 S',
        'driver_name': 'Alice',
        'current_driver_name': 'Alice',
        'is_active': true,
        'on_time_pct': 90,
        'late_pct': 3,
        'missed_pct': 3,
        'collection_pct': 96,
        'drivers': [
          spell('a-alice', 'Alice', '2026-12-07', null, null, null, 'current'),
          spell(
            'a-didier',
            'Didier',
            '2026-10-27',
            '2026-11-29',
            '2026-10-27',
            '2026-11-29',
            'former',
            days: 34,
            collection: 96,
            onTime: 81,
            late: 11,
            missed: 8,
          ),
        ],
        'weekly': [
          {
            'week': '2026-11-23',
            'collection_pct': 86,
            'parts': [
              {'assignment_id': 'a-didier', 'collection_pct': 86},
            ],
          },
          {'week': '2026-11-30', 'collection_pct': null, 'parts': []},
        ],
      });
      expect(row.header.title, 'TD 912 S');
      expect(row.header.line, '2 drivers in this period');
      expect(row.drivers.map((d) => d.spell.datesText(today)), ['Starts 7 Dec · no days yet', '27 Oct – 29 Nov']);
      expect(row.drivers[1].rates.onTimePct, 81);
      expect(row.weekly.map((w) => w.idle), [false, true]);
      expect(row.weekly.first.parts, [('a-didier', 86)]);
    });

    test('November only: one former driver; his own rates at the top', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v1',
        'plate': 'TD 912 S',
        'driver_name': 'Didier',
        'current_driver_name': 'Alice',
        'is_active': true,
        'on_time_pct': 70,
        'collection_pct': 96,
        'drivers': [
          spell(
            'a-didier',
            'Didier',
            '2026-10-27',
            '2026-11-29',
            '2026-11-01',
            '2026-11-29',
            'former',
            days: 29,
            collection: 95,
            onTime: 80,
            late: 10,
            missed: 10,
          ),
        ],
        'weekly': [],
      });
      expect(
        [row.header.title, row.header.tag, row.header.line],
        ['TD 912 S · Didier', 'former', 'Drove 27 Oct – 29 Nov · now Alice'],
      );
      expect(row.topRates.onTimePct, 80);
      expect(row.topRates.collectionPct, 95);
    });

    test('this month: only the new driver, before his first day', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v1',
        'plate': 'TD 912 S',
        'driver_name': 'Alice',
        'current_driver_name': 'Alice',
        'is_active': true,
        'drivers': [spell('a-alice', 'Alice', '2026-12-07', null, null, null, 'current')],
      });
      expect([row.header.title, row.header.line], ['TD 912 S · Alice', 'Starts 7 Dec · no days yet']);
    });

    test('no driver now', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v1',
        'plate': 'TD 912 S',
        'driver_name': 'Didier',
        'current_driver_name': null,
        'is_active': false,
        'drivers': [spell('a-didier', 'Didier', '2026-10-27', '2026-11-29', '2026-11-01', '2026-11-29', 'former')],
      });
      expect(row.header.line, 'Drove 27 Oct – 29 Nov · No driver now');
    });

    test('an older server (no drivers): the old label', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v2',
        'plate': 'TD 500 A',
        'driver_name': 'Eric',
        'is_active': true,
        'on_time_pct': 100,
        'weekly': [
          {'week': '2026-11-30', 'collection_pct': 100},
        ],
      });
      expect([row.header.title, row.header.line], ['TD 500 A · Eric', null]);
      expect(row.topRates.onTimePct, 100);
      expect(row.weekly.single.parts, isEmpty);
    });
  });

  test('the calendar names each driver of a bike, oldest first', () {
    final didier = ReportSpell(
      assignmentId: 'a-didier',
      driverName: 'Didier',
      startDate: DateTime(2026, 10, 27),
      endDate: DateTime(2026, 11, 29),
      state: SpellState.former,
    );
    final alice = ReportSpell(
      assignmentId: 'a-alice',
      driverName: 'Alice',
      startDate: DateTime(2026, 12, 7),
      state: SpellState.current,
    );
    expect(calendarDriverLines([alice, didier]), ['Didier until 29 Nov', 'Alice from 7 Dec']);
  });

  group('owner payment reports: ranking', () {
    Map<String, dynamic> part(String id, String name, String state, {int onTime = 0, int missed = 0}) => {
      'assignment_id': id,
      'driver_id': 'd-$id',
      'driver_name': name,
      'start_date': id == 'a-alice' ? '2026-12-07' : '2026-10-27',
      'end_date': id == 'a-alice' ? null : '2026-11-29',
      'shown_from': null,
      'shown_to': null,
      'state': state,
      'is_active': true,
      'on_time': onTime,
      'missed': missed,
      'expected': (onTime + missed) * 6000,
      'collected': onTime * 6000,
    };

    test('each driver of a bike is ranked on his own days', () {
      final rows = [
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Didier',
          'period_start': '2026-11-23',
          'period_end': '2026-11-29',
          'on_time': 6,
          'missed': 1,
          'parts': [part('a-didier', 'Didier', 'former', onTime: 6, missed: 1)],
        }),
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Alice',
          'period_start': '2026-11-30',
          'period_end': '2026-12-06',
          'parts': [part('a-alice', 'Alice', 'current')],
        }),
      ];
      final ranked = rankDrivers(rows);
      expect(ranked.map((d) => (d.driverName, d.spell!.tag, d.onTimePct)), [
        ('Didier', 'former', 86),
        ('Alice', 'current', null),
      ]);
      expect(ranked.first.assignmentId, 'a-didier');
    });

    test('only drivers with counted days are ranked; no-day drivers and former drivers are apart', () {
      final rows = [
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Didier',
          'period_start': '2026-11-23',
          'period_end': '2026-11-29',
          'parts': [part('a-didier', 'Didier', 'former', onTime: 6, missed: 1)],
        }),
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Alice',
          'period_start': '2026-11-30',
          'period_end': '2026-12-06',
          'parts': [part('a-alice', 'Alice', 'current')],
        }),
        PeriodRow.parse({
          'vehicle_id': 'v2',
          'plate': 'TD 500 A',
          'driver_name': 'Eric',
          'period_start': '2026-11-30',
          'period_end': '2026-12-06',
          'parts': [part('a-eric', 'Eric', 'current', onTime: 3, missed: 2)],
        }),
      ];
      final s = rankingSections(rows);
      expect(s.ranked.map((d) => d.driverName), ['Eric']);
      expect(s.noDays.map((d) => d.driverName), ['Alice']);
      expect(s.former.map((d) => d.driverName), ['Didier'], reason: 'not ranked above Eric although his rate is higher');
    });

    test('a week before the bike had a driver adds no empty row', () {
      final rows = [
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Alice',
          'period_start': '2026-10-19',
          'period_end': '2026-10-25',
          'parts': <Map<String, dynamic>>[],
        }),
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Didier',
          'period_start': '2026-11-23',
          'period_end': '2026-11-29',
          'on_time': 6,
          'parts': [part('a-didier', 'Didier', 'former', onTime: 6)],
        }),
      ];
      expect(rankDrivers(rows).map((d) => d.driverName), ['Didier']);
    });

    test('an older server (no parts at all) is still ranked per bike', () {
      final rows = [
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Didier',
          'period_start': '2026-11-23',
          'period_end': '2026-11-29',
          'on_time': 6,
        }),
      ];
      expect(rankDrivers(rows).map((d) => d.driverName), ['Didier']);
    });
  });

  // TD 912 S, week of 30 Nov: Didier left on 29 Nov still owing Tue 24 Nov (6,000), Alice
  // starts on 7 Dec. The bike owes 6,000 that week, so Didier is named under it.
  group('a former driver who still owes is listed under his bike', () {
    final owing = Assignment(
      id: 'a-didier',
      vehicleId: 'v1',
      plate: 'TD 912 S',
      driverId: 'd-didier',
      driverName: 'Didier',
      startDate: DateTime(2026, 10, 27),
      endDate: DateTime(2026, 11, 29),
      state: AssignmentState.ended,
      owed: 6000,
      daysOwed: 1,
      oldestOwed: DateTime(2026, 11, 24),
    );
    final week = ReportPeriod.custom(DateTime(2026, 11, 30), today, today);

    test('owner Collections: after his time, with the amount and the day', () {
      final bike = CollectionsReport.build(
        data(),
        week,
        assignments: [owing, alice, eric],
        today: today,
      ).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(bike.mainDrivers.map((d) => d.spell.driverName), ['Alice']);
      expect(bike.owing.map((d) => d.spell.driverName), ['Didier']);
      final d = bike.owing.single.spell;
      expect([d.tag, d.datesText(today)], ['former', 'Drove 27 Oct – 29 Nov']);
      expect(stillOwesText(d, amounts: true, capital: true), 'Still owes 6,000 RWF · 1 day (Tue 24 Nov)');
      // He isn't one of the period's drivers: the bike still reads as Alice's.
      expect([bike.header.title, bike.header.line], ['TD 912 S · Alice', 'Starts 7 Dec · no days yet']);
      expect(calendarDriverLines(bike.drivers.map((d) => d.spell)), ['Alice from 7 Dec']);
    });

    test('... not when he drove in the period (he is listed anyway), nor when he owes nothing', () {
      final nov = CollectionsReport.build(data(), november, assignments: [owing, alice, eric], today: today);
      expect(nov.rows.firstWhere((r) => r.vehicle.id == 'v1').owing, isEmpty);
      final paid = build(week).rows.firstWhere((r) => r.vehicle.id == 'v1');
      expect(paid.drivers.map((d) => d.spell.driverName), ['Alice']);
    });

    test('manager report: days only, never an amount', () {
      final row = ManagerReportRow.fromJson({
        'vehicle_id': 'v1',
        'plate': 'TD 912 S',
        'driver_name': 'Alice',
        'current_driver_name': 'Alice',
        'is_active': true,
        'drivers': [
          {
            'assignment_id': 'a-alice',
            'name': 'Alice',
            'start_date': '2026-12-07',
            'state': 'current',
            'days': 0,
            'owes_only': false,
            'owes_days': 0,
          },
          {
            'assignment_id': 'a-didier',
            'name': 'Didier',
            'start_date': '2026-10-27',
            'end_date': '2026-11-29',
            'state': 'former',
            'days': 0,
            'payback_only': false,
            'owes_only': true,
            'owes_days': 1,
            'owes_oldest': '2026-11-24',
          },
        ],
        'weekly': <Map<String, dynamic>>[],
      });
      expect(row.mainDrivers.map((d) => d.spell.driverName), ['Alice']);
      expect(row.owing.map((d) => d.spell.driverName), ['Didier']);
      expect(row.header.title, 'TD 912 S · Alice');
      final d = row.owing.single.spell;
      expect(d.owesAmount, isNull);
      expect(stillOwesText(d, amounts: false, capital: true), 'Still owes 1 day (Tue 24 Nov)');
      expect(stillOwesText(d, amounts: true), 'still owes 1 day (Tue 24 Nov)', reason: 'no amount to show');
    });

    test('several days: since the oldest', () {
      final s = ReportSpell(
        assignmentId: 'a',
        driverName: 'Didier',
        startDate: DateTime(2026, 10, 27),
        state: SpellState.former,
        owesDays: 3,
        owesOldest: DateTime(2026, 11, 24),
        owesAmount: 18000,
      );
      expect(stillOwesText(s, amounts: true), 'still owes 18,000 RWF · 3 days (since Tue 24 Nov)');
      expect(stillOwesText(s, amounts: false), 'still owes 3 days (since Tue 24 Nov)');
    });

    test('ranking: a former driver shows what he still owed at the end of the range', () {
      Map<String, dynamic> didier(String from, String to, {bool owesOnly = false, int onTime = 0, int missed = 0}) => {
        'assignment_id': 'a-didier',
        'driver_name': 'Didier',
        'start_date': '2026-10-27',
        'end_date': '2026-11-29',
        'shown_from': owesOnly ? null : from,
        'shown_to': owesOnly ? null : to,
        'state': 'former',
        'on_time': onTime,
        'missed': missed,
        'owes_only': owesOnly,
        'owes_days': 1,
        'owes_oldest': '2026-11-24',
        'owes_amount': 6000,
        'arrears_end_amount': 6000,
      };
      final rows = [
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Didier',
          'period_start': '2026-11-23',
          'period_end': '2026-11-29',
          'parts': [didier('2026-11-23', '2026-11-29', onTime: 6, missed: 1)],
        }),
        PeriodRow.parse({
          'vehicle_id': 'v1',
          'plate': 'TD 912 S',
          'driver_name': 'Alice',
          'period_start': '2026-11-30',
          'period_end': '2026-12-06',
          'arrears_end_amount': 6000,
          'parts': [didier('2026-11-30', '2026-12-06', owesOnly: true)],
        }),
      ];
      final s = rankingSections(rows);
      expect(s.former.map((d) => (d.driverName, d.stillOwes)), [
        ('Didier', 'still owes 6,000 RWF · 1 day (Tue 24 Nov)'),
      ]);
      expect(s.former.single.settled, 7, reason: 'his week after leaving adds no days');
    });
  });
}
