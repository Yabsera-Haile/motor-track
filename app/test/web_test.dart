// The managers' website: signing in, no access, an ended session, signing
// out, the screens, and the layout on a phone browser and a computer.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/manager.dart';
import 'package:motor_track/data/manager_repo.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/format.dart';
import 'package:motor_track/ui/manager_screens.dart';
import 'package:motor_track/web/web_app.dart';
import 'package:motor_track/web/web_auth.dart';

const grace = Member(id: 'm1', name: 'Grace', role: 'manager');

class FakeAuth implements WebAuth {
  FakeAuth(this.answers, {this.refusal});

  /// What check() answers, one per call (the last one repeats).
  final List<WebAccess> answers;
  @override
  final String? refusal;
  final _changes = StreamController<void>.broadcast();
  int checks = 0;
  int signIns = 0;
  int signOuts = 0;

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<WebAccess> check() async {
    final a = answers[checks.clamp(0, answers.length - 1)];
    checks++;
    return a;
  }

  @override
  Future<void> signIn() async => signIns++;

  @override
  Future<void> signOut() async => signOuts++;
}

class FakeApi implements ManagerApi {
  /// While false, bikes() and alerts() answer null, the way the database does
  /// once a session has ended or an account was switched off.
  bool allowed = true;
  int calls = 0;

  @override
  Future<List<ManagerBike>?> bikes() async {
    calls++;
    if (!allowed) return null;
    return [
      ManagerBike(
        id: 'b1',
        plate: 'RD 202 B',
        driverName: 'Eric Nsengiyumva',
        phone: '+250788000318',
        isActive: true,
        startDate: DateTime(2026, 11, 1),
        today: null,
        owed: const [],
        last7: const [],
      ),
    ];
  }

  @override
  Future<List<ManagerFormerDriver>> formerDrivers() async => const [];

  @override
  Future<List<ManagerAlert>?> alerts() async {
    calls++;
    if (!allowed) return null;
    return [
      ManagerAlert(
        id: 'a1',
        type: 'missed_day',
        vehicleId: 'b1',
        title: 'Day missed',
        body: 'RD 202 B · Eric didn\'t pay for Mon.',
        createdAt: DateTime.utc(2026, 11, 17, 5),
      ),
    ];
  }

  @override
  Future<TeamSettings> settings() async => TeamSettings.fallback;

  @override
  Future<Map<DateTime, ManagerDay>> calendar(String vehicleId, DateTime from, DateTime to) async {
    calls++;
    final today = kigaliToday();
    return {today: ManagerDay(date: today, status: DueStatus.onTime)};
  }

  @override
  Future<List<DateTime>> paymentTimes(String vehicleId) async => [DateTime.utc(2026, 11, 17, 6, 30)];

  @override
  Future<List<ManagerReportRow>> report(DateTime from, DateTime to) async {
    calls++;
    return const [
      ManagerReportRow(
        vehicleId: 'b1',
        plate: 'RD 202 B',
        driverName: 'Eric Nsengiyumva',
        isActive: true,
        onTimePct: 80,
        latePct: 10,
        missedPct: 10,
        collectionPct: 90,
        weekly: [],
      ),
    ];
  }
}

Future<void> pumpWeb(WidgetTester tester, FakeAuth auth, FakeApi api, {Size size = const Size(400, 800)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(WebApp(auth: auth, api: api));
  await settle(tester);
}

/// Lets loads, routes and dialogs finish. (Not pumpAndSettle: the Reports
/// tab waits behind Home with a spinner that never settles.)
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// No error wording anywhere on screen.
void expectNoError() {
  expect(find.textContaining('rror'), findsNothing);
  expect(find.textContaining("Couldn't"), findsNothing);
}

const _noAccess = "This account doesn't have access. Contact the person who gave you access.";

/// The no-access screen: the one plain message, and nothing that tells why
/// (not added, switched off, removed) or where things are in the app.
void expectNoAccess() {
  expect(find.text(_noAccess), findsOneWidget);
  for (final word in [
    'Settings',
    'Manage team',
    'Website accounts',
    'switched off',
    'removed',
    'owner',
    'invit',
    '›',
    '→',
  ]) {
    expect(find.textContaining(word), findsNothing, reason: 'the no-access screen says nothing about "$word"');
  }
}

void main() {
  setUp(() => managerOnWeb = true);

  group('signed out', () {
    testWidgets('shows Sign in with Google and nothing else', (tester) async {
      final auth = FakeAuth([const SignedOut()]);
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      expect(find.text('Sign in with Google'), findsOneWidget);
      expect(api.calls, 0, reason: 'no data before signing in');
      await tester.tap(find.text('Sign in with Google'));
      expect(auth.signIns, 1);
      expectNoError();
    });

    testWidgets('the sign-in page names no session rules', (tester) async {
      await pumpWeb(tester, FakeAuth([const SignedOut()]), FakeApi());
      for (final word in ['7 days', 'days', 'signed out after', 'without use', 'session']) {
        expect(find.textContaining(word), findsNothing, reason: 'the sign-in page mentions "$word"');
      }
    });
  });

  group('no access', () {
    testWidgets('a Google account Supabase refused (not invited, switched off): No access, no data', (tester) async {
      final auth = FakeAuth([const SignedOut()], refusal: 'Motor Track accounts are by invitation only.');
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      expectNoAccess();
      expect(api.calls, 0);
      expect(auth.checks, 0);
      expect(find.textContaining('invitation only'), findsNothing, reason: 'plain words, not the raw error');
    });

    testWidgets('signed in but not a manager\'s website account: No access, no data', (tester) async {
      final auth = FakeAuth([const NoAccess(email: 'someone@gmail.com'), const SignedOut()]);
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      expectNoAccess();
      expect(find.text('Signed in as someone@gmail.com'), findsOneWidget);
      expect(api.calls, 0);
      await tester.tap(find.text('Use another Google account'));
      await settle(tester);
      expect(auth.signOuts, 1);
      expect(find.text('Sign in with Google'), findsOneWidget);
    });

    testWidgets('not added, switched off and removed all read exactly the same', (tester) async {
      final texts = <List<String>>[];
      for (final auth in [
        FakeAuth([const SignedOut()], refusal: 'Motor Track accounts are by invitation only. Ask an owner to add you.'),
        FakeAuth([const SignedOut()], refusal: 'User is banned'),
        FakeAuth([const NoAccess()]),
      ]) {
        await pumpWeb(tester, auth, FakeApi());
        expectNoAccess();
        texts.add([for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? '']);
      }
      expect(texts[1], texts[0]);
      expect(texts[2], texts[0]);
    });

    testWidgets('with no email known, no "Signed in as" line', (tester) async {
      await pumpWeb(tester, FakeAuth([const NoAccess()]), FakeApi());
      expectNoAccess();
      expect(find.textContaining('Signed in as'), findsNothing);
    });
  });

  group('signed in', () {
    testWidgets('a manager sees her bikes; Sign out goes back to Sign in', (tester) async {
      final auth = FakeAuth([const Allowed(grace, email: 'grace@gmail.com')]);
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      expect(find.textContaining('RD 202 B'), findsOneWidget);
      await tester.tap(find.text('Account'));
      await settle(tester);
      expect(find.text('Grace'), findsOneWidget);
      expect(find.textContaining('grace@gmail.com'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await settle(tester);
      expect(auth.signOuts, 1);
      expect(find.text('Sign in with Google'), findsOneWidget);
      expectNoError();
    });

    testWidgets('the session ends (Sign out now, 7 days): back to Sign in, never an error', (tester) async {
      final auth = FakeAuth([const Allowed(grace), const SignedOut()]);
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      expect(find.textContaining('RD 202 B'), findsOneWidget);
      api.allowed = false; // the database answers nothing now
      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expect(auth.checks, 2, reason: 'it asks again why');
      expect(find.text('Sign in with Google'), findsOneWidget);
      expect(find.textContaining('RD 202 B'), findsNothing, reason: 'no data left on screen');
      expectNoError();
    });

    testWidgets('switched off while signed in: No access, no data', (tester) async {
      final auth = FakeAuth([const Allowed(grace), const NoAccess()]);
      final api = FakeApi();
      await pumpWeb(tester, auth, api);
      api.allowed = false;
      await tester.tap(find.byTooltip('Refresh'));
      await settle(tester);
      expectNoAccess();
      expect(find.textContaining('RD 202 B'), findsNothing);
    });

    testWidgets("can't reach the server: says so, with Try again", (tester) async {
      final auth = _ThrowingAuth();
      await pumpWeb(tester, auth, FakeApi());
      expect(find.text("Can't reach the server"), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });

  group('the screens', () {
    testWidgets('driver page: the calendar, payment times, and Call with the number and Copy', (tester) async {
      final api = FakeApi();
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), api, size: const Size(1280, 900));
      await tester.tap(find.textContaining('RD 202 B'));
      await settle(tester);
      expect(find.text('Eric Nsengiyumva'), findsOneWidget);
      expect(find.text('Last 5 weeks'), findsOneWidget);
      expect(find.text('Payments'), findsOneWidget);
      expect(find.textContaining('Paid on time'), findsOneWidget);

      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      await tester.tap(find.text('Call'));
      await settle(tester);
      expect(find.text('+250 788 000 318'), findsOneWidget);
      await tester.tap(find.text('Copy'));
      await settle(tester);
      expect(copied, ['+250788000318']);
      expect(find.text('Number copied.'), findsOneWidget);
    });

    testWidgets('Message: the text, Copy message and the number on the website', (tester) async {
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), FakeApi());
      await tester.tap(find.byTooltip('Message Eric Nsengiyumva'));
      await settle(tester);
      expect(find.text('Open in SMS app'), findsOneWidget);
      expect(find.text('Copy message'), findsOneWidget);
      expect(find.text('+250 788 000 318'), findsOneWidget);
    });

    testWidgets('reports with the period picker', (tester) async {
      final api = FakeApi();
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), api);
      await tester.tap(find.text('Reports').last);
      await settle(tester);
      for (final p in ManagerPeriod.values) {
        expect(find.text(p.label), findsOneWidget);
      }
      expect(find.text('90%'), findsOneWidget);
      await tester.tap(find.text(ManagerPeriod.values.first.label));
      await settle(tester);
      expect(find.text('90%'), findsOneWidget);
    });

    testWidgets('her alerts', (tester) async {
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), FakeApi());
      await tester.tap(find.byTooltip('Alerts'));
      await settle(tester);
      expect(find.text('Day missed'), findsOneWidget);
      expect(find.textContaining("didn't pay for Mon"), findsOneWidget);
    });

    testWidgets('no amount anywhere', (tester) async {
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), FakeApi());
      expect(find.textContaining('RWF'), findsNothing);
      expect(find.text('Deposits'), findsNothing);
    });
  });

  group('layout', () {
    testWidgets('a phone browser: the bottom bar', (tester) async {
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), FakeApi(), size: const Size(390, 844));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a computer: the side rail, at a readable width', (tester) async {
      await pumpWeb(tester, FakeAuth([const Allowed(grace)]), FakeApi(), size: const Size(1920, 1080));
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(tester.getSize(find.byType(WebShell)).width, lessThanOrEqualTo(1100));
      expect(tester.takeException(), isNull);
    });
  });
}

class _ThrowingAuth extends FakeAuth {
  _ThrowingAuth() : super(const [SignedOut()]);

  @override
  Future<WebAccess> check() async => throw Exception('offline');
}
