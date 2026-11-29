import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/manager.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/repo.dart';
import 'package:motor_track/data/team.dart';
import 'package:motor_track/ui/manager_screens.dart' show managerDayLabel;

final today = DateTime(2026, 11, 18); // Wed
ManagerDay day(int d, DueStatus s) => ManagerDay(date: DateTime(2026, 11, d), status: s);

ManagerBike bike({List<ManagerDay> owed = const [], ManagerDay? today, bool active = true}) => ManagerBike(
  id: 'b',
  plate: 'RD 202 B',
  driverName: 'Eric Nsengiyumva',
  phone: '+250788000318',
  isActive: active,
  startDate: DateTime(2026, 11, 1),
  today: today,
  owed: owed,
  last7: const [],
);

CardState card(ManagerBike b, {int hour = 15, int minute = 0}) => describeManagerCard(
  b,
  deadline: '20:00',
  today: today,
  now: DateTime(2026, 11, 18, hour, minute),
  grace: const Duration(hours: 14),
);

void main() {
  group('owed, in days (no amounts)', () {
    test('"Owes 1 day (Mon)" and more', () {
      expect(owedText([day(16, DueStatus.missed)], today), 'Owes 1 day (Mon)');
      expect(owedText([day(16, DueStatus.missed), day(17, DueStatus.missed)], today), 'Owes 2 days (Mon, Tue)');
      expect(owedText(const [], today), isNull);
    });

    test('"Owes part of Mon", alone or with full days', () {
      expect(owedText([day(16, DueStatus.partial)], today), 'Owes part of Mon');
      expect(
        owedText([day(16, DueStatus.missed), day(17, DueStatus.partialOpen)], today),
        'Owes 1 day (Mon) and part of Tue',
      );
    });

    test('days more than a week back get a date', () {
      expect(owedText([day(9, DueStatus.missed)], today), 'Owes 1 day (Mon 9 Nov)');
    });
  });

  group('the manager\'s card', () {
    test('yesterday still before 14:00 is amber, "due by 14:00 (late)"', () {
      final s = card(bike(owed: [day(17, DueStatus.open)], today: day(18, DueStatus.open)), hour: 10);
      expect(s.label, 'Not paid yet');
      expect(s.note, 'Owes 1 day (Tue) · due by 14:00 (late)');
      expect([s.tone, s.noteTone], [Tone.warn, Tone.warn]);
    });

    test('from 14:00 it is arrears: red', () {
      final s = card(bike(owed: [day(17, DueStatus.missed)], today: day(18, DueStatus.open)), hour: 14);
      expect(s.note, 'Owes 1 day (Tue)');
      expect([s.tone, s.noteTone], [Tone.bad, Tone.bad]);
    });

    test('nothing owed: grey until 20:00, red after', () {
      expect(card(bike(today: day(18, DueStatus.open))).tone, Tone.mute);
      expect(card(bike(today: day(18, DueStatus.open)), hour: 20, minute: 5).note, 'Not paid by 20:00');
      expect(card(bike(today: day(18, DueStatus.open)), hour: 20, minute: 5).tone, Tone.bad);
    });

    test('paid, partial, excused', () {
      expect(card(bike(today: day(18, DueStatus.onTime))).label, 'Paid');
      expect(card(bike(today: day(18, DueStatus.partialOpen))).label, 'Partial');
      final excused = ManagerDay(date: today, status: DueStatus.excused, excuseReason: null);
      expect(card(bike(today: excused)).label, 'Excused · Other');
    });

    test('nothing on the card is a number of francs', () {
      final s = card(
        bike(owed: [day(16, DueStatus.partial), day(17, DueStatus.missed)], today: day(18, DueStatus.partial)),
      );
      expect('${s.label} ${s.detail} ${s.note}', isNot(matches(RegExp(r'RWF|\d{3,}'))));
    });
  });

  group('the manager\'s message', () {
    test('day wording: "you haven\'t paid for Mon and Tue"', () {
      final m = managerMessage(
        bike(owed: [day(16, DueStatus.missed), day(17, DueStatus.partial)]),
        today,
        language: 'english',
      );
      expect(
        m,
        "Hello Eric, you haven't paid for Mon and Tue for motorcycle RD 202 B. "
        'Please send it as soon as possible. Thank you.',
      );
    });

    test('Kinyarwanda first, then English, with no amounts', () {
      final m = managerMessage(bike(owed: [day(16, DueStatus.missed)]), today);
      expect(m.split('\n\n'), hasLength(2));
      expect(m, startsWith('Muraho Eric'));
      expect(m, contains('16/11'));
      expect(m, isNot(contains('RWF')));
    });

    test('nothing owed from before: today\'s reminder', () {
      expect(managerMessage(bike(), today, language: 'english'), contains("today's payment for motorcycle RD 202 B"));
    });
  });

  group('the team (owners)', () {
    final link = TeamRequest(
      id: 'r1',
      kind: 'link',
      memberId: 'aline',
      createdAt: DateTime.utc(2026, 11, 18, 8),
      expiresAt: DateTime.utc(2026, 11, 19, 8),
    );
    final demote = TeamRequest(
      id: 'r2',
      kind: 'demote',
      memberId: 'bob',
      requestedBy: 'aline',
      newRole: 'member',
      createdAt: DateTime.utc(2026, 11, 18, 8),
      expiresAt: DateTime.utc(2026, 11, 19, 8),
    );
    String name(String? id) => switch (id) {
      'aline' => 'Aline',
      'bob' => 'Bob',
      _ => 'someone',
    };

    test('nobody approves a phone claiming to be them, or their own request', () {
      expect(cannotDecide(link, 'aline'), contains('another owner'));
      expect(cannotDecide(link, 'bob'), isNull);
      expect(cannotDecide(demote, 'aline'), 'Waiting for another owner to approve.');
      expect(cannotDecide(demote, 'bob'), isNull, reason: 'the other owner decides');
    });

    test('requests in plain words', () {
      expect(requestText(link, name), 'A new phone wants to sign in as Aline');
      expect(requestText(demote, name), 'Aline asks to make Bob a member');
    });

    test('the log in plain words', () {
      final e = TeamLogEntry(
        at: DateTime.utc(2026, 11, 18, 13, 2),
        action: 'signed_out',
        actor: 'aline',
        memberId: 'bob',
      );
      expect(teamLogText(e, name), 'Wed 18 Nov 15:02 · A phone of Bob was signed out (by Aline)');
      expect(teamResultText('needs_approval'), 'Sent to the other owner to approve.');
      expect(teamResultText('last_owner'), 'The team needs at least one owner.');
    });

    test('"I\'m new" waits for an owner too', () {
      final join = TeamRequest.fromJson({
        'id': 'r3',
        'kind': 'join',
        'member_id': null,
        'new_name': 'Diane',
        'created_at': '2026-11-18T08:00:00Z',
        'expires_at': '2026-11-19T08:00:00Z',
      });
      expect(join.memberId, isNull);
      expect(requestText(join, name), 'A new phone wants to join the team as Diane');
      expect(cannotDecide(join, 'aline'), isNull, reason: 'any owner may approve a new person');
      expect(
        teamLogText(TeamLogEntry(at: DateTime.utc(2026, 11, 18, 8), action: 'join_requested', detail: 'Diane'), name),
        'Wed 18 Nov 10:00 · A new phone asked to join as Diane',
      );
      expect(
        teamLogText(
          TeamLogEntry(at: DateTime.utc(2026, 11, 18, 8), action: 'join_approved', actor: 'aline', memberId: 'bob'),
          name,
        ),
        'Wed 18 Nov 10:00 · Bob joined the team (approved (by Aline))',
      );
    });

    test('website accounts in plain words', () {
      WebAccount account({String? disabledAt, String? lastUsed, bool signedIn = false}) => WebAccount.fromJson({
        'user_id': 'u1',
        'email': 'diane@gmail.com',
        'member_id': 'm1',
        'name': 'Diane',
        'role': 'manager',
        'created_at': '2026-11-18T08:00:00Z',
        'disabled_at': disabledAt,
        'last_used_at': lastUsed,
        'signed_in': signedIn,
      });
      expect(webAccountStatus(account()), 'Not signed in yet');
      expect(
        webAccountStatus(account(lastUsed: '2026-11-18T13:02:00Z', signedIn: true)),
        'Signed in · last used Wed 18 Nov 15:02',
      );
      expect(webAccountStatus(account(lastUsed: '2026-11-18T13:02:00Z')), 'Signed out · last used Wed 18 Nov 15:02');
      expect(webAccountStatus(account(disabledAt: '2026-11-18T13:02:00Z')), 'Switched off Wed 18 Nov');
      expect(account(disabledAt: '2026-11-18T13:02:00Z').disabled, isTrue);
      expect(webAccountResultText('email_taken'), contains('already has an account'));
      expect(webAccountResultText('not_owner'), 'Only an owner can do this.');
      expect(webAccountResultText('something new'), contains('Couldn'));
      expect(webAccountResultText('member_removed'), contains('add it again'));
      expect(
        teamLogText(
          TeamLogEntry(
            at: DateTime.utc(2026, 11, 18, 8),
            action: 'web_account_enabled',
            actor: 'aline',
            memberId: 'bob',
          ),
          name,
        ),
        "Wed 18 Nov 10:00 · Bob's website account was turned back on (by Aline)",
      );
      expect(
        teamLogText(
          TeamLogEntry(
            at: DateTime.utc(2026, 11, 18, 8),
            action: 'web_account_created',
            actor: 'aline',
            memberId: 'bob',
            detail: 'bob@gmail.com',
          ),
          name,
        ),
        'Wed 18 Nov 10:00 · Bob got a website account (bob@gmail.com) (by Aline)',
      );
      expect(
        teamLogText(
          TeamLogEntry(at: DateTime.utc(2026, 11, 18, 8), action: 'web_signed_out', actor: 'aline', memberId: 'bob'),
          name,
        ),
        'Wed 18 Nov 10:00 · Bob was signed out of the website (by Aline)',
      );
    });

    test('a Reader paused when its person was made a manager', () {
      final p = TeamPhone.fromJson({
        'id': 'd1',
        'member_id': 'bob',
        'is_reader': true,
        'created_at': '2026-11-18T08:00:00Z',
        'reader_paused_at': '2026-11-18T09:00:00Z',
      });
      expect(p.readerPaused, isTrue);
      expect(p.readerAllowed, isFalse);
      expect(
        TeamPhone.fromJson({'id': 'd2', 'member_id': 'bob', 'created_at': '2026-11-18T08:00:00Z'}).readerPaused,
        isFalse,
      );
      expect(
        teamLogText(TeamLogEntry(at: DateTime.utc(2026, 11, 18, 8), action: 'reader_paused', memberId: 'bob'), name),
        "Wed 18 Nov 10:00 · Bob's phone stopped reading MoMo payments (made a manager)",
      );
      expect(
        teamLogText(
          TeamLogEntry(at: DateTime.utc(2026, 11, 18, 8), action: 'reader_allowed', actor: 'aline', memberId: 'bob'),
          name,
        ),
        "Wed 18 Nov 10:00 · Bob's phone may read MoMo payments again (by Aline)",
      );
    });

    test('a manager is read from the member row', () {
      expect(Member.fromRow({'id': 'g', 'name': 'Grace', 'role': 'manager'}).role, 'manager');
      expect(Member.fromRow({'id': 'g', 'name': 'Grace', 'removed_at': '2026-11-18T10:00:00Z'}).removed, isTrue);
    });
  });

  group('the manager\'s periods', () {
    final today = DateTime(2026, 11, 18); // Wed
    final first = DateTime(2026, 1, 10);
    (DateTime, DateTime) r(ManagerPeriod p, {(DateTime, DateTime)? custom}) =>
        managerRange(p, today, firstDay: first, custom: custom);

    test('this week, this month, the last 3 and 12 months', () {
      expect(r(ManagerPeriod.thisWeek), (DateTime(2026, 11, 16), today));
      expect(r(ManagerPeriod.thisMonth), (DateTime(2026, 11, 1), today));
      expect(r(ManagerPeriod.last3Months), (DateTime(2026, 8, 19), today));
      expect(r(ManagerPeriod.last12Months), (DateTime(2025, 11, 19), today));
    });

    test('all time starts with the first bike; custom stops at today', () {
      expect(r(ManagerPeriod.allTime), (first, today));
      expect(r(ManagerPeriod.custom, custom: (DateTime(2026, 3, 1), DateTime(2027, 1, 1))), (
        DateTime(2026, 3, 1),
        today,
      ));
      expect(r(ManagerPeriod.custom), (today, today), reason: 'nothing picked yet');
    });
  });

  test('the manager\'s calendar: missed and paid later, by time only', () {
    final paid = ManagerDay.fromJson({
      'date': '2026-11-17',
      'status': 'missed',
      'paid_later_at': '2026-11-18T16:25:00Z',
    });
    final owed = ManagerDay.fromJson({'date': '2026-11-19', 'status': 'missed'});
    expect([paid.cell, owed.cell], [DayCell.missPaid, DayCell.miss]);
    expect(managerDayLabel(paid), 'Missed · paid Wed 18 Nov 18:25');
    expect(managerDayLabel(owed), 'Missed');
  });
}
