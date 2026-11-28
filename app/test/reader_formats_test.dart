import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/models.dart';
import 'package:motor_track/reader/fallback_parser.dart';
import 'package:motor_track/reader/reader_service.dart';
import 'package:motor_track/reader/sms_template.dart';
import 'package:motor_track/ui/review_screen.dart';

// Three anonymised M-Money messages from November 2026. The first uses MTN's
// second wording: no phone after the name, "Your new balance" and
// "Financial Transaction Id". ReaderParserTest.kt uses the same three.
const accountWording =
    'You have received 6000 RWF from XXX NSENGIYUMVA on your mobile money account at 2026-11-27 20:27:03. '
    'Message from Sender:XXX NSENGIYUMVA,AcctId:XXXXXX318,FSP:Airtel. Your new balance:7029 RWF. '
    'Financial Transaction Id: 48907312265.';
const mtnWording =
    'You have received 6000 RWF from Jean HABIMANA (*********247) at 2026-11-27 20:38:48 . Balance:13029 RWF. '
    'FT Id: 48907645193.';
const airtelWording =
    'You have received 6000 RWF from Patrick UWIMANA (*********762) at 2026-11-25 21:45:39. Message from sender: '
    'Sender:Patrick UWIMANA,AcctId:738164502,FSPId:073,FSP:Airtel. Balance:10369 RWF. FT Id: 48861479027.';

Vehicle bike(String id, String plate, String phone, List<String> names) => Vehicle(
  id: id,
  driverName: 'Driver $id',
  plate: plate,
  phone: phone,
  momoUsernames: names,
  amount: 6000,
  frequency: Frequency.daily,
  firstDueDate: null,
  restWeekdays: const [],
  startDate: DateTime(2026, 10, 1),
  isActive: true,
);

void main() {
  final all = TemplateSet.withBuiltIns();

  group('the built-in formats', () {
    test('the first wording did not fit the old single template', () {
      expect(SmsTemplate.mtnDefault.parse(accountWording), isNull);
      expect(SmsTemplate.mtnDefault.parse(mtnWording), isNotNull);
      expect(SmsTemplate.mtnDefault.parse(airtelWording), isNotNull);
    });

    test('reads the account wording', () {
      final p = all.parse(accountWording)!;
      expect(p.amount, 6000);
      expect(p.name, 'XXX NSENGIYUMVA');
      expect(p.phone, isNull, reason: 'this wording has no phone');
      expect(p.txId, '48907312265');
      expect(p.paidAt, DateTime.utc(2026, 11, 27, 18, 27, 3), reason: '20:27 in Kigali is 18:27 UTC');
      expect(all.match(accountWording), same(SmsTemplate.mtnAccount));
    });

    test('still reads the other two, with the phone', () {
      final a = all.parse(mtnWording)!;
      expect([a.amount, a.name, a.phone, a.txId], [6000, 'Jean HABIMANA', '*********247', '48907645193']);
      expect(a.paidAt, DateTime.utc(2026, 11, 27, 18, 38, 48));
      final b = all.parse(airtelWording)!;
      expect([b.amount, b.name, b.phone, b.txId], [6000, 'Patrick UWIMANA', '*********762', '48861479027']);
      expect(all.match(mtnWording), same(SmsTemplate.mtnDefault));
    });

    test('neither reads the other\'s wording', () {
      expect(SmsTemplate.mtnAccount.parse(mtnWording), isNull);
      expect(SmsTemplate.mtnAccount.parse(airtelWording), isNull);
    });

    test('still ignores money sent out', () {
      expect(
        all.parse('You have transferred 5000 RWF to Grace (*********777) at 2026-11-03 10:00:00. Fee: 100 RWF.'),
        isNull,
      );
    });

    test('a format made with Fix is added, not swapped in', () {
      final fix = SmsTemplate('Received RWF {amount} from {name}. Ref {txid}.');
      final set = TemplateSet.withBuiltIns(fix);
      expect(set.templates, [SmsTemplate.mtnDefault, SmsTemplate.mtnAccount, fix]);
      expect(set.parse('Received RWF 6000 from Jean MUGABO. Ref AB12.')?.txId, 'AB12');
      expect(set.parse(mtnWording)?.txId, '48907645193');
      expect(TemplateSet.withBuiltIns(SmsTemplate.mtnDefault).templates, hasLength(2), reason: 'no repeats');
    });

    test('the pattern handed to Android stays the same (ReaderParserTest.kt pins it too)', () {
      expect(
        SmsTemplate.mtnAccount.regexSource,
        r'^\s*\s*You\s*have\s*received\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*RWF\s*from\s*(.+?)\s*on\s*your\s*mobile\s*money\s*account\s*at\s*'
        r'(\d{4}-\d{2}-\d{2}\s+\d{1,2}:\d{2}(?::\d{2})?)\s*(?:.*?)\s*balance:\s*(?:.*?)\s*RWF\.\s*Financial\s*Transaction\s*Id:\s*'
        r'([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)\s*\.\s*',
      );
      expect(SmsTemplate.mtnAccount.groups, ['amount', 'name', 'datetime', 'txid']);
      expect(SmsTemplate.retiredRegexes, [SmsTemplate.mtnBeforeRegex]);
    });
  });

  group('catch-up import', () {
    test('finds payments in both wordings', () {
      final vehicles = [
        bike('a', 'RD 101 A', '0788000247', ['Jean HABIMANA']),
        bike('b', 'RD 202 B', '0788000318', ['XXX NSENGIYUMVA']),
        bike('c', 'RD 303 C', '0788000762', ['Patrick UWIMANA']),
      ];
      final found = findCatchUp(
        [
          InboxSms(body: accountWording, date: DateTime.utc(2026, 11, 27, 18, 27, 10)),
          InboxSms(body: mtnWording, date: DateTime.utc(2026, 11, 27, 18, 39)),
          InboxSms(body: airtelWording, date: DateTime.utc(2026, 11, 25, 19, 46)),
        ],
        all,
        vehicles,
        DateTime.utc(2026, 11, 1),
      );
      expect(found.map((f) => (f.vehicle.plate, f.payment.txId)), [
        ('RD 303 C', '48861479027'),
        ('RD 202 B', '48907312265'),
        ('RD 101 A', '48907645193'),
      ]);
    });
  });

  group('the fallback parser (Needs review)', () {
    test('finds every field of the account wording on its own', () {
      final f = FallbackFields.parse(accountWording);
      expect(f.amount, 6000, reason: 'the amount received, not the balance');
      expect(f.name, 'XXX NSENGIYUMVA');
      expect(f.phone, isNull);
      expect(f.paidAt, DateTime.utc(2026, 11, 27, 18, 27, 3));
      expect(f.txId, '48907312265');
      expect(f.complete, isTrue);
    });

    test('works on the other wordings too', () {
      final a = FallbackFields.parse(mtnWording);
      expect([a.amount, a.name, a.phone, a.txId], [6000, 'Jean HABIMANA', '*********247', '48907645193']);
      final b = FallbackFields.parse(airtelWording);
      expect([b.amount, b.name, b.phone, b.txId], [6000, 'Patrick UWIMANA', '*********762', '48861479027']);
    });

    test('guesses what it can from a wording nobody has seen', () {
      // Invented: the amount after the currency, a "Ref" id, no date.
      final f = FallbackFields.parse('Y\'ello. You received RWF 12,500 from Aline UWASE. Ref: CI241123.0901.B54321. Bal: 900 RWF');
      expect(f.amount, 12500);
      expect(f.name, 'Aline UWASE');
      expect(f.txId, 'CI241123.0901.B54321');
      expect(f.paidAt, isNull);
    });

    test('leaves out what it can\'t find', () {
      final f = FallbackFields.parse('You have received money. Balance:7029 RWF.');
      expect(f.amount, isNull, reason: 'the balance is never taken for the amount');
      expect(f.txId, isNull);
      expect(f.complete, isFalse);
    });

    test('suggests the bike by name, else by the last 3 phone digits', () {
      final vehicles = [
        bike('a', 'RD 101 A', '0788000247', ['Jean HABIMANA']),
        bike('b', 'RD 202 B', '0788000318', ['Eric NSENGIYUMVA']),
      ];
      expect(guessVehicle(vehicles, 'jean  habimana', null)?.plate, 'RD 101 A');
      expect(guessVehicle(vehicles, 'Someone', '*********318')?.plate, 'RD 202 B');
    });

    test('a masked first name is matched by the surname, when only one bike has it', () {
      final vehicles = [
        bike('a', 'RD 101 A', '0788000247', ['Jean HABIMANA']),
        bike('b', 'RD 202 B', '0788000318', ['Eric NSENGIYUMVA']),
      ];
      expect(guessVehicle(vehicles, 'XXX NSENGIYUMVA', null)?.plate, 'RD 202 B');
      expect(guessVehicle([...vehicles, bike('c', 'RD 303 C', '0788000999', ['Aline NSENGIYUMVA'])], 'XXX NSENGIYUMVA', null),
          isNull, reason: 'two bikes share the surname');
    });
  });

  group('Needs review items', () {
    ReviewSms item(String id, String body, {Map<String, Object?>? parsed}) => ReviewSms.fromMap({
      'id': id,
      'smsId': 7,
      'address': 'M-Money',
      'body': body,
      'date': DateTime.utc(2026, 11, 27, 18, 28).millisecondsSinceEpoch,
      'reason': parsed == null ? 'unreadable' : 'unknown_name',
      'parsed': parsed,
    });

    test('a read message keeps what the phone\'s template read', () {
      final r = item('sms:7', accountWording, parsed: {
        'amount': 6000,
        'name': 'XXX NSENGIYUMVA',
        'phone': null,
        'txId': '48907312265',
        'paidAtMillis': DateTime.utc(2026, 11, 27, 18, 27, 3).millisecondsSinceEpoch,
      });
      expect(r.unknownName, isTrue);
      expect([r.fields.amount, r.fields.name, r.fields.txId], [6000, 'XXX NSENGIYUMVA', '48907312265']);
      expect(r.fields.paidAt, DateTime.utc(2026, 11, 27, 18, 27, 3));
    });

    test('an unreadable one falls back to the field-by-field guess', () {
      final r = item('h:1', accountWording);
      expect(r.unknownName, isFalse);
      expect(r.fields.txId, '48907312265');
    });

    test('"Not a driver" takes every message from that name off the list', () {
      final items = [
        item('sms:1', accountWording, parsed: {'amount': 6000, 'name': 'XXX NSENGIYUMVA', 'txId': 'A'}),
        item('sms:2', 'x', parsed: {'amount': 3000, 'name': 'xxx  nsengiyumva', 'txId': 'B'}),
        item('sms:3', mtnWording, parsed: {'amount': 6000, 'name': 'Jean HABIMANA', 'txId': 'C'}),
      ];
      expect(sameName(items, 'XXX NSENGIYUMVA').map((m) => m.id), ['sms:1', 'sms:2']);
    });
  });
}
