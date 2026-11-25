import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/reader/sms_template.dart';

const sample =
    'You have received 6000 RWF from Xxx MUGABO (*********123) at 2026-11-02 19:57:24 . Balance:25000 RWF. FT Id: 30012345678.';

// Money sent to MTN MoMo from an Airtel number (made-up names and numbers).
const airtel =
    'You have received 6000 RWF from XXX HABIMANA (*****915) at 2026-11-22 21:55:57. Message from sender: '
    'Sender:XXX HABIMANA,AcctId:730000001,FSPId:073,FSP:Airtel. Balance:8909 RWF. FT Id: 32100000001.';
const airtelOther =
    'You have received 6000 RWF from Olivier NSENGIMANA (*****422) at 2026-11-22 06:33:18. Message from sender: '
    'Sender:Olivier NSENGIMANA,AcctId:730000002,FSPId:073,FSP:Airtel. Balance:10309 RWF. FT Id: 32100000002.';

void main() {
  final mtn = SmsTemplate.mtnDefault;

  test('reads the real M-Money sample', () {
    final p = mtn.parse(sample)!;
    expect(p.amount, 6000);
    expect(p.name, 'Xxx MUGABO');
    expect(p.phone, '*********123');
    expect(p.txId, '30012345678');
    expect(p.paidAt, DateTime.utc(2026, 11, 2, 17, 57, 24), reason: '19:57 in Kigali is 17:57 UTC');
  });

  test('amounts with thousands separators and multi-word names', () {
    final p = mtn.parse(
      'You have received 12,000 RWF from Jean Claude NIYONSABA (*********021) at 2026-11-03 07:05:00 . Balance:28,917 RWF. FT Id: 31670000001.',
    )!;
    expect(p.amount, 12000);
    expect(p.name, 'Jean Claude NIYONSABA');
  });

  test('tolerates spacing and line-break differences', () {
    final p = mtn.parse(
      'You have received  6000 RWF from Eric  MUGISHA (*********118)\nat 2026-11-03 15:00:00. Balance:9000 RWF.FT Id:31670000002.',
    )!;
    expect(p.name, 'Eric MUGISHA');
    expect(p.txId, '31670000002');
  });

  test('reads money sent from an Airtel number', () {
    final p = mtn.parse(airtel)!;
    expect(p.amount, 6000);
    expect(p.name, 'XXX HABIMANA');
    expect(p.phone, '*****915');
    expect(p.txId, '32100000001');
    expect(p.paidAt, DateTime.utc(2026, 11, 22, 19, 55, 57));
    final q = mtn.parse(airtelOther)!;
    expect([q.amount, q.name, q.phone, q.txId], [6000, 'Olivier NSENGIMANA', '*****422', '32100000002']);
  });

  test('ignores other M-Money messages', () {
    expect(
      mtn.parse('You have transferred 5000 RWF to Grace (*********777) at 2026-11-03 10:00:00. Fee: 100 RWF.'),
      isNull,
    );
    expect(mtn.parse('Your bundle balance is 1.2 GB'), isNull);
  });

  test('builds a template from a sample and the fields the user confirmed', () {
    final t = SmsTemplate.fromSample(sample, {
      'amount': '6000',
      'name': 'Xxx MUGABO',
      'phone': '*********123',
      'datetime': '2026-11-02 19:57:24',
      'skip': '25000',
      'txid': '30012345678',
    });
    expect(
      t.pattern,
      'You have received {amount} RWF from {name} ({phone}) at {datetime} . Balance:{skip} RWF. FT Id: {txid}.',
    );
    final p = t.parse(
      'You have received 3000 RWF from Eric MUGISHA (*********118) at 2026-11-03 15:00:00 . Balance:19917 RWF. FT Id: 31670000003.',
    )!;
    expect([p.amount, p.name, p.txId], [3000, 'Eric MUGISHA', '31670000003']);
  });

  test('a template built by hand fits other drivers, not just the sample', () {
    final fields = {
      'amount': '6000',
      'name': 'XXX HABIMANA',
      'phone': '*****915',
      'datetime': '2026-11-22 21:55:57',
      'txid': '32100000001',
    };
    // With the balance marked, and without (then it is just another number).
    for (final (t, balance) in [
      (SmsTemplate.fromSample(airtel, {...fields, 'skip': '8909'}), '{skip}'),
      (SmsTemplate.fromSample(airtel, fields), '{num}'),
    ]) {
      expect(
        t.pattern,
        'You have received {amount} RWF from {name} ({phone}) at {datetime}. Message from sender: '
        'Sender:{skip},AcctId:{num},FSPId:{num},FSP:Airtel. Balance:$balance RWF. FT Id: {txid}.',
        reason: "the sender's name again, the account id and the balance change from message to message",
      );
      final p = t.parse(airtelOther)!;
      expect([p.name, p.phone, p.txId], ['Olivier NSENGIMANA', '*****422', '32100000002']);
    }
  });

  test('a template built by hand for a different wording', () {
    // Invented wording: the phone isn't marked and the date isn't in YYYY-MM-DD form.
    const a = 'Received RWF 6,000 from Jean MUGABO 0781234567 on 22/11/2026 21:55. Ref AB12345678. New balance RWF 8,909.';
    const b = 'Received RWF 12,500 from Aline UWASE 0789876543 on 23/11/2026 07:05. Ref CD87654321. New balance RWF 21,409.';
    final t = SmsTemplate.fromSample(a, {'amount': '6,000', 'name': 'Jean MUGABO', 'txid': 'AB12345678'});
    expect(
      t.pattern,
      'Received RWF {amount} from {name} {num} on {num}/{num}/{num} {num}:{num}. Ref {txid}. New balance RWF {num},{num}.',
    );
    final p = t.parse(b)!;
    expect([p.amount, p.name, p.txId], [12500, 'Aline UWASE', 'CD87654321'], reason: 'the name stops before the phone');
    expect(p.paidAt, isNull, reason: 'no date field, so the time the phone got the SMS is used');
  });

  test('transaction ids with dots, dashes or slashes', () {
    const a = 'You got 6000 RWF from Jean MUGABO. Trans ID: CI241122.1534.A12345. Balance 8909 RWF.';
    final t = SmsTemplate.fromSample(a, {'amount': '6000', 'name': 'Jean MUGABO', 'txid': 'CI241122.1534.A12345'});
    expect(t.parse(a)?.txId, 'CI241122.1534.A12345');
    expect(
      t.parse('You got 3000 RWF from Eric MUGISHA. Trans ID: CI241123.0901.B54321. Balance 11909 RWF.')?.txId,
      'CI241123.0901.B54321',
    );
    expect(mtn.parse(sample)!.txId, '30012345678', reason: 'the full stop after an MTN FT Id is not part of it');
  });

  test('money sent through MTN from a bank or another network', () {
    final p = mtn.parse(
      'You have received 50000 RWF from Jean MUGABO (*****123) at 2026-11-22 10:00:00. Message from sender: '
      'Sender:Jean MUGABO,AcctId:000123,FSPId:040,FSP:SomeBank. Balance:58909 RWF. FT Id: 32100000009.',
    )!;
    expect([p.amount, p.name, p.txId], [50000, 'Jean MUGABO', '32100000009']);
  });

  test('a template must capture amount, name and transaction id', () {
    expect(() => SmsTemplate('You have received {amount} RWF'), throwsArgumentError);
  });

  test('spots messages that look like money received', () {
    expect(SmsTemplate.looksLikeIncoming('Y\'ello! You have received 6000 RWF from ...'), isTrue);
    expect(SmsTemplate.looksLikeIncoming('Your bundle is active'), isFalse);
  });

  test('the pattern handed to Android stays the same (ReaderParserTest.kt pins it too)', () {
    expect(
      SmsTemplate.mtnDefault.regexSource,
      r'^\s*\s*You\s*have\s*received\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*RWF\s*from\s*(.+?)\s*\(\s*([*0-9][*0-9 ]*?)\s*\)'
      r'\s*at\s*(\d{4}-\d{2}-\d{2}\s+\d{1,2}:\d{2}(?::\d{2})?)\s*(?:.*?)\s*Balance:\s*(?:.*?)\s*RWF\.\s*FT\s*Id:\s*'
      r'([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)\s*\.\s*',
    );
    expect(SmsTemplate.mtnDefault.groups, ['amount', 'name', 'phone', 'datetime', 'txid']);
  });

  test('the pattern Readers saved before 0.6.2 reads MTN only', () {
    // Phones compare mtnBeforeRegex to their saved pattern before switching to the new one.
    // Same text as the pattern 0.6.1 handed to Android (and oldRegex in ReaderParserTest.kt).
    final old = RegExp(SmsTemplate.mtnBeforeRegex, caseSensitive: false, dotAll: true);
    expect(old.hasMatch(sample), isTrue);
    expect(old.hasMatch(airtel), isFalse, reason: 'why the switch is needed');
  });

  test('raw fields give the exact text to highlight', () {
    final f = mtn.rawFields(sample)!;
    expect(f['amount'], '6000');
    expect(f['name'], 'Xxx MUGABO');
    expect(f['datetime'], '2026-11-02 19:57:24');
  });
}
