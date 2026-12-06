// Drivers and their time on each bike (0.11.0): reading the database rows,
// totals per bike and per driver, payments that paid an earlier bike,
// written-off days, and what managers see (days, never amounts).
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/history.dart';
import 'package:motor_track/data/manager.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/owner_reports.dart';

Map<String, dynamic> assignmentRow(
  String id, {
  required String vehicle,
  required String plate,
  required String driver,
  required String name,
  required String start,
  String? end,
  String state = 'current',
  int owed = 0,
  int days = 0,
  int paid = 0,
  int credit = 0,
  int expected = 0,
  int writtenOff = 0,
}) => {
  'id': id,
  'vehicle_id': vehicle,
  'plate': plate,
  'driver_id': driver,
  'driver_name': name,
  'start_date': start,
  'end_date': end,
  'state': state,
  'amount': 6000,
  'frequency': 'daily',
  'is_active': true,
  'owed': owed,
  'days_owed': days,
  'paid_to_days': paid,
  'credit': credit,
  'expected': expected,
  'written_off': writtenOff,
};

void main() {
  group('assignments', () {
    final moses1 = Assignment.fromRow(
      assignmentRow(
        'a1',
        vehicle: 'v918',
        plate: 'TD 918 S',
        driver: 'moses',
        name: 'Moses',
        start: '2026-11-01',
        end: '2026-11-15',
        state: 'ended',
        owed: 12000,
        days: 2,
        paid: 78000,
        expected: 90000,
      ),
    );
    final moses2 = Assignment.fromRow(
      assignmentRow(
        'a2',
        vehicle: 'v912',
        plate: 'TD 912 S',
        driver: 'moses',
        name: 'Moses',
        start: '2026-11-16',
        paid: 30000,
        credit: 3000,
        expected: 30000,
      ),
    );

    test('read from v_assignments', () {
      expect(moses1.ended, isTrue);
      expect(moses1.dates, 'Sun 1 Nov – Sun 15 Nov');
      expect(moses2.dates, 'From Mon 16 Nov');
      expect(moses2.state, AssignmentState.current);
      expect(moses2.collected, 33000, reason: 'paid days and credit both count for the assignment');
    });

    test('a driver who moved bikes: his total is both bikes, each bike keeps its own', () {
      final driver = AssignmentTotals([moses1, moses2]);
      expect(driver.collected, 111000);
      expect(driver.owed, 12000);
      expect(driver.daysOwed, 2);
      expect(AssignmentTotals([moses1]).owed, 12000, reason: 'arrears from the earlier bike count for that bike');
      expect(AssignmentTotals([moses2]).owed, 0);
    });

    test('a former driver reads as former', () {
      final d = Driver.fromRow({
        'id': 'g',
        'name': 'Didier',
        'phone': '+250788000111',
        'momo_usernames': ['Xxx DIDIER', 'Xxx UMUTONI'],
        'current_assignment_id': null,
        'last_plate': 'TD 912 S',
        'last_end_date': '2026-11-29',
        'owed': 6000,
        'days_owed': 1,
      });
      expect(d.isFormer, isTrue);
      expect(d.lastEndDate, DateTime(2026, 11, 29));
      expect(d.daysOwed, 1);
    });
  });

  group('payments', () {
    test('a payment that paid an earlier bike first', () {
      final p = PaymentRow.fromRow({
        'id': 'p',
        'amount': 18000,
        'paid_at': '2026-11-20T10:00:00Z',
        'source': 'cash',
        'vehicle_id': 'v912',
        'assignment_id': 'a2',
        'for_assignment_id': 'a1',
        'allocations': [
          {
            'amount': 6000,
            'dues': {'due_date': '2026-11-14', 'vehicle_id': 'v918'},
          },
          {
            'amount': 6000,
            'dues': {'due_date': '2026-11-15', 'vehicle_id': 'v918'},
          },
          {
            'amount': 6000,
            'dues': {'due_date': '2026-11-20', 'vehicle_id': 'v912'},
          },
        ],
      });
      expect(p.covers, [(DateTime(2026, 11, 20), 6000)], reason: 'only this bike\'s days in its calendar');
      expect(p.elsewhere.length, 2);
      expect(p.credit, 0);
      expect(p.placedByTeam, isTrue);
      expect(p.coverText, 'Paid 2 days on an earlier bike + Fri 20 Nov');
    });

    test('rows before 0.11.0 (no bike on the allocation) read as before', () {
      final p = PaymentRow.fromRow({
        'id': 'p',
        'amount': 9000,
        'paid_at': '2026-11-20T10:00:00Z',
        'source': 'momo',
        'allocations': [
          {
            'amount': 6000,
            'dues': {'due_date': '2026-11-20'},
          },
        ],
      });
      expect(p.covers, [(DateTime(2026, 11, 20), 6000)]);
      expect(p.elsewhere, isEmpty);
      expect(p.credit, 3000);
    });
  });

  group('written-off days', () {
    final day = DateTime(2026, 11, 24);
    final row = DueRow.fromRow({
      'id': 'd',
      'due_date': '2026-11-24',
      'kind': 'due',
      'amount_due': 0,
      'amount_paid': 0,
      'status': 'written_off',
      'sent_in_period': 0,
      'written_off_amount': 6000,
      'assignment_id': 'a1',
    });

    test('read from v_dues', () {
      expect(row.status, DueStatus.writtenOff);
      expect(row.writtenOffAmount, 6000);
      expect(row.assignmentId, 'a1');
      expect(cellForStatus(DueStatus.writtenOff), DayCell.excused);
    });

    test('the calendar explains them', () {
      final v = Vehicle(
        id: 'v',
        driverName: 'Didier',
        plate: 'TD 912 S',
        phone: '',
        momoUsernames: const [],
        amount: 6000,
        frequency: Frequency.daily,
        firstDueDate: null,
        restWeekdays: const [],
        startDate: DateTime(2026, 10, 27),
        isActive: false,
      );
      final (title, text) = describeDay(day, row, const [], v, today: DateTime(2026, 12, 6), deadline: '20:00');
      expect(title, 'Tue 24 Nov · Written off');
      expect(text, '6,000 RWF written off. Nothing more is owed.');
    });
  });

  group('known drivers', () {
    test('says why a driver matched', () {
      final m = DriverMatch.fromRow({
        'id': 'g',
        'name': 'Didier',
        'last_plate': 'TD 912 S',
        'same_phone': true,
        'same_names': ['Xxx UMUTONI'],
        'days_owed': 1,
      });
      expect(m.why, 'same phone number · same MoMo name: Xxx UMUTONI');
      expect(m.where, 'Drove TD 912 S');
      expect(DriverMatch.fromRow({'id': 'x', 'name': 'Didier'}).why, 'same name');
    });
  });

  group('managers: days, never amounts', () {
    test('a bike\'s drivers and former drivers', () {
      final b = ManagerBike.fromJson({
        'id': 'v',
        'plate': 'TD 912 S',
        'driver_name': '',
        'phone': '',
        'driver_id': null,
        'start_date': '2026-10-20',
        'drivers': [
          {'driver_id': 'g', 'name': 'Didier', 'start_date': '2026-10-20', 'end_date': '2026-11-29', 'days_owed': 1},
        ],
      });
      expect(b.hasDriver, isFalse);
      expect(b.drivers.single.dates, 'Tue 20 Oct – Sun 29 Nov');
      expect(owesDays(b.drivers.single.daysOwed), 'owes 1 day');
      expect(owesDays(3), 'owes 3 days');
      expect(owesDays(0), 'owes nothing');
      final f = ManagerFormerDriver.fromJson({
        'driver_id': 'g',
        'name': 'Didier',
        'last_plate': 'TD 912 S',
        'last_end_date': '2026-11-29',
        'days_owed': 1,
      });
      expect(f.daysOwed, 1);
    });

    test('a bike from before 0.11.0 still has its driver', () {
      final b = ManagerBike.fromJson({'id': 'v', 'plate': 'P', 'driver_name': 'Eric', 'start_date': '2026-11-01'});
      expect(b.hasDriver, isTrue);
    });
  });

  test('owner arrears: a former driver is labelled', () {
    final r = ArrearsRow.fromJson({
      'vehicle_id': 'v',
      'plate': 'TD 912 S',
      'driver_name': 'Didier',
      'owed': 6000,
      'days_owed': 1,
      'ended': true,
      'end_date': '2026-11-29',
    });
    expect(r.title, 'TD 912 S · Didier (former, until Sun 29 Nov)');
  });
}
