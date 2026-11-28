import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/data/phone.dart';
import 'package:motor_track/ui/call_driver.dart';
import 'package:motor_track/ui/vehicle_card.dart';

Vehicle bike({String phone = '0788123456', bool active = true}) => Vehicle(
  id: 'v',
  driverName: 'Eric Nsengiyumva',
  plate: 'RD 202 B',
  phone: phone,
  momoUsernames: const ['Eric NSENGIYUMVA'],
  amount: 6000,
  frequency: Frequency.daily,
  firstDueDate: null,
  restWeekdays: const [],
  startDate: DateTime(2026, 10, 1),
  isActive: active,
);

const unpaid = CardState(CardKind.unpaid, 'Not paid yet', '0 of 6,000', 'Due by 20:00', Tone.mute, Tone.mute);
const paid = CardState(CardKind.paid, 'Paid', '6,000 at 08:10', 'Nothing owed', Tone.ok, Tone.mute);

void main() {
  group('phone numbers are stored as +250', () {
    test('every way a Rwandan number is written', () {
      for (final raw in [
        '0788123456',
        '0788 123 456',
        '788123456',
        '250788123456',
        '+250 788 123 456',
        '00250788123456',
        '(078) 812-3456',
      ]) {
        expect(normalizePhone(raw), '+250788123456', reason: raw);
      }
    });

    test('a foreign number keeps its country code', () {
      expect(normalizePhone('+256 772 123 456'), '+256772123456');
    });

    test('not a usable number', () {
      for (final raw in ['', '   ', '0788', '07881234567', '2507881234', 'call me', '+12']) {
        expect(normalizePhone(raw), isNull, reason: raw);
      }
    });

    test('shown with spaces', () {
      expect(displayPhone('0788123456'), '+250 788 123 456');
      expect(displayPhone('+250788123456'), '+250 788 123 456');
      expect(displayPhone('12'), '12', reason: 'unusable numbers are shown as stored');
    });

    test('search finds a number however it is typed', () {
      for (final q in ['0788', '788123', '250788', '+250 788', '456']) {
        expect(phoneMatches('+250788123456', q), isTrue, reason: q);
        expect(phoneMatches('0788123456', q), isTrue, reason: 'old row, $q');
      }
      expect(phoneMatches('+250788123456', '07'), isFalse, reason: 'fewer than 3 digits');
      expect(phoneMatches('+250788123456', '0799'), isFalse);
    });
  });

  test('the Not paid list: switched on, unpaid or part paid', () {
    expect(isNotPaidYet(bike(), CardKind.unpaid), isTrue);
    expect(isNotPaidYet(bike(), CardKind.partial), isTrue);
    expect(isNotPaidYet(bike(), CardKind.paid), isFalse);
    expect(isNotPaidYet(bike(active: false), CardKind.unpaid), isFalse);
  });

  group('the Call button', () {
    final dialled = <Object?>[];
    setUp(() {
      dialled.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('motor_track/phone'),
        (call) async {
          dialled.add(call.arguments);
          return true;
        },
      );
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('motor_track/phone'),
        null,
      ),
    );

    Widget card(CardState state, {required VoidCallback onCall}) => MaterialApp(
      home: Scaffold(
        body: VehicleCard(
          vehicle: bike(),
          state: state,
          days: List.filled(7, DayCell.ok),
          today: DateTime(2026, 11, 3),
          onOpen: () {},
          onToggle: (_) {},
          onRecordPayment: () {},
          onMessage: () {},
          onCall: onCall,
          onEdit: () {},
          onDelete: () {},
        ),
      ),
    );

    testWidgets('each row of the Not paid list has one', (tester) async {
      var calls = 0;
      await tester.pumpWidget(card(unpaid, onCall: () => calls++));
      await tester.tap(find.byTooltip('Call Eric Nsengiyumva'));
      expect(calls, 1);

      await tester.pumpWidget(card(paid, onCall: () => calls++));
      expect(find.byTooltip('Call Eric Nsengiyumva'), findsNothing, reason: 'a paid bike has it only in the menu');
    });

    testWidgets('the card menu has Call next to Message driver', (tester) async {
      var calls = 0;
      await tester.pumpWidget(card(paid, onCall: () => calls++));
      await tester.tap(find.byTooltip('More actions'));
      await tester.pumpAndSettle();
      final items = tester.widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>)).map((i) => i.value);
      expect(items, ['pay', 'message', 'call', 'edit', 'delete']);
      await tester.tap(find.text('Call'));
      await tester.pumpAndSettle();
      expect(calls, 1);
    });

    Future<void> press(WidgetTester tester, Vehicle v) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => CallButton(onPressed: () => callDriver(context, v, onEdit: () {})),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Call'));
      await tester.pump();
    }

    testWidgets('opens the dialer with the +250 number (ACTION_DIAL)', (tester) async {
      await press(tester, bike(phone: '0788 123 456'));
      expect(dialled, [
        {'number': '+250788123456'},
      ]);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a bike with no number says so, and nothing is dialled', (tester) async {
      await press(tester, bike(phone: ''));
      expect(dialled, isEmpty);
      expect(find.text('RD 202 B has no phone number. Add the driver\'s number to call them.'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Edit'), findsOneWidget);
    });

    testWidgets('an incomplete number says so too', (tester) async {
      await press(tester, bike(phone: '0788'));
      expect(dialled, isEmpty);
      expect(find.textContaining('isn\'t complete'), findsOneWidget);
    });
  });
}
