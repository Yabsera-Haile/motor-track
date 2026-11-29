import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/manager.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/readers.dart';
import 'package:motor_track/ui/manager_screens.dart';

final now = DateTime.utc(2026, 11, 18, 13, 0);
Device reader(String member, {Duration? ago, bool isReader = true}) => Device(
  id: 'd-$member',
  memberId: member,
  isReader: isReader,
  lastCheckedAt: ago == null ? null : now.subtract(ago),
);
String name(String? id) => switch (id) {
  'aline' => 'Aline',
  'bob' => 'Bob',
  _ => 'someone',
};

void main() {
  group('the Home line shows each Reader', () {
    test('"Readers: Aline 2 min · Bob 7 h", the quiet one red', () {
      final e = readerEntries(
        [reader('bob', ago: const Duration(hours: 7)), reader('aline', ago: const Duration(minutes: 2))],
        name,
        now: now,
        silenceHours: 6,
      );
      expect(readerLineText(e), 'Readers: Aline 2 min · Bob 7 h');
      expect([for (final r in e) r.quiet], [false, true], reason: 'Bob is past the 6 h "Reader offline alert" time');
    });

    test('uses the "Reader offline alert" setting, not a fixed 6 hours', () {
      final phones = [reader('bob', ago: const Duration(hours: 7))];
      expect(readerEntries(phones, name, now: now, silenceHours: 12).single.quiet, isFalse, reason: '12 h setting');
      expect(readerEntries(phones, name, now: now, silenceHours: 3).single.quiet, isTrue, reason: '3 h setting');
      expect(
        readerEntries(phones, name, now: now, silenceHours: 7).single.quiet,
        isTrue,
        reason: 'exactly at the time',
      );
    });

    test('one Reader, no Reader, a Reader that never checked', () {
      expect(
        readerLineText(readerEntries([reader('aline', ago: Duration.zero)], name, now: now, silenceHours: 6)),
        'Reader: Aline just now',
      );
      expect(
        readerLineText(readerEntries([reader('aline', isReader: false)], name, now: now, silenceHours: 6)),
        'No Reader set up',
      );
      final never = readerEntries([reader('bob')], name, now: now, silenceHours: 6).single;
      expect([never.ago, never.quiet], ['never', true]);
    });

    test('both quiet: both red', () {
      final e = readerEntries(
        [reader('aline', ago: const Duration(hours: 8)), reader('bob', ago: const Duration(hours: 30))],
        name,
        now: now,
        silenceHours: 6,
      );
      expect(readerLineText(e), 'Readers: Aline 8 h · Bob 30 h');
      expect(e.every((r) => r.quiet), isTrue);
    });
  });

  // The Reader line lives only on the team's Home (HomeScreen), which a manager
  // never gets: the start screen sends her to ManagerShell. Her bike card has none.
  testWidgets('a manager\'s bike card: no Reader line, no amounts', (tester) async {
    final bike = ManagerBike(
      id: 'b',
      plate: 'RD 202 B',
      driverName: 'Eric',
      phone: '+250788000318',
      isActive: true,
      startDate: DateTime(2026, 11, 1),
      today: ManagerDay(date: DateTime(2026, 11, 18), status: DueStatus.open),
      owed: [ManagerDay(date: DateTime(2026, 11, 17), status: DueStatus.partial)],
      last7: const [],
    );
    final today = DateTime(2026, 11, 18);
    final state = describeManagerCard(bike, deadline: '20:00', today: today, now: DateTime(2026, 11, 18, 15));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ManagerBikeCard(bike: bike, state: state, today: today, onOpen: () {}, onCall: () {}, onMessage: () {}),
        ),
      ),
    );
    expect(find.textContaining('RD 202 B'), findsOneWidget);
    expect(find.textContaining('Owes part of Tue'), findsOneWidget);
    expect(find.textContaining('Reader'), findsNothing);
    expect(find.textContaining(RegExp(r'RWF|\d,\d{3}')), findsNothing);
    expect(find.byTooltip('Call Eric'), findsOneWidget);
    expect(find.byTooltip('Message Eric'), findsOneWidget);
  });
}
