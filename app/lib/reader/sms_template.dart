/// Reads payments out of M-Money SMS using a template such as
///
///   You have received {amount} RWF from {name} ({phone}) at {datetime} . Balance:{skip} RWF. FT Id: {txid}.
///
/// Literal text must match (spacing and case may vary); placeholders capture
/// the parts we need. {skip} matches anything and is thrown away (the balance
/// is never read or shared). {num} matches a number and is thrown away too;
/// templates made with Fix use it for numbers that change between messages.
class SmsTemplate {
  SmsTemplate(this.pattern) : _regex = _compile(pattern) {
    for (final f in const ['amount', 'name', 'txid']) {
      if (!_order.contains(f)) throw ArgumentError('Template needs a {$f} placeholder: $pattern');
    }
  }

  /// MTN Rwanda's wording as of November 2026. Money sent from another network
  /// (e.g. Airtel) adds "Message from sender: Sender:…,AcctId:…,FSP:Airtel."
  /// before the balance, so anything may stand between the date and "Balance".
  static final mtnDefault = SmsTemplate(
    'You have received {amount} RWF from {name} ({phone}) at {datetime}{skip}Balance:{skip} RWF. FT Id: {txid}.',
  );

  /// MTN's second wording (seen November 2026, money from Airtel): no phone
  /// after the name, "Your new balance" and "Financial Transaction Id".
  static final mtnAccount = SmsTemplate(
    'You have received {amount} RWF from {name} on your mobile money account at {datetime}{skip}'
    'balance:{skip} RWF. Financial Transaction Id: {txid}.',
  );

  /// The formats every Reader knows, tried in this order. A Reader phone gets
  /// any it lacks when the app opens (see [retiredRegexes]).
  static final builtIns = [mtnDefault, mtnAccount];

  /// Built-in patterns of earlier versions, dropped from Reader phones that still have them.
  static const retiredRegexes = [mtnBeforeRegex];

  /// The pattern Readers set up before 0.6.2 saved on the phone (the built-in
  /// wording then, which only read money sent from MTN). Phones still on it are
  /// switched to [mtnDefault] when the app opens. Kept as the exact text the
  /// phones saved, since the phone compares it character by character.
  static const mtnBeforeRegex =
      r'^\s*\s*You\s*have\s*received\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*RWF\s*from\s*(.+?)\s*\(\s*([*0-9][*0-9 ]*?)\s*\)'
      r'\s*at\s*(\d{4}-\d{2}-\d{2}\s+\d{1,2}:\d{2}(?::\d{2})?)\s*\.\s*Balance:\s*(?:.*?)\s*RWF\.\s*FT\s*Id:\s*([A-Za-z0-9]+)\s*\.\s*';

  static const placeholders = ['amount', 'name', 'phone', 'datetime', 'txid', 'skip'];

  final String pattern;
  final RegExp _regex;

  /// The compiled pattern, handed to the Android background reader. It only
  /// uses syntax Java regex reads the same way (flags: case-insensitive, dot-all).
  String get regexSource => _regex.pattern;

  /// Which field each capture group of [regexSource] holds, in order.
  List<String> get groups => List.unmodifiable(_order);

  /// The exact text each field matched in [body], for highlighting; null if it doesn't fit.
  Map<String, String>? rawFields(String body) {
    final m = _regex.firstMatch(body);
    if (m == null) return null;
    return {for (var i = 0; i < _order.length; i++) _order[i]: m.group(i + 1)!};
  }

  late final List<String> _order = _placeholder
      .allMatches(pattern)
      .map((m) => m.group(1)!)
      .where((f) => f != 'skip' && f != 'num')
      .toList();

  static final _placeholder = RegExp(r'\{(amount|name|phone|datetime|txid|skip|num)\}');

  static const _captures = {
    'amount': r'([0-9][0-9,]*(?:\.[0-9]+)?)',
    'name': r'(.+?)',
    'phone': r'([*0-9][*0-9 ]*?)',
    'datetime': r'(\d{4}-\d{2}-\d{2}\s+\d{1,2}:\d{2}(?::\d{2})?)',
    // Letters and digits, with dots, dashes or slashes inside (e.g. CI241122.1534.A12345).
    'txid': r'([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)',
    'skip': r'(?:.*?)',
    'num': r'(?:\d+)',
  };

  static RegExp _compile(String pattern) {
    final out = StringBuffer(r'^\s*');
    var last = 0;
    for (final m in _placeholder.allMatches(pattern)) {
      out.write(_literal(pattern.substring(last, m.start)));
      out.write(_captures[m.group(1)!]);
      last = m.end;
    }
    out.write(_literal(pattern.substring(last)));
    return RegExp(out.toString(), caseSensitive: false, dotAll: true);
  }

  /// Escapes literal text; any run of spaces may be missing or repeated.
  static String _literal(String s) => s
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .map(RegExp.escape)
      .join(r'\s*')
      .let((body) => body.isEmpty ? r'\s*' : '\\s*$body\\s*');

  /// Null when the message doesn't fit the template.
  ParsedPayment? parse(String body) {
    final m = _regex.firstMatch(body);
    if (m == null) return null;
    final values = <String, String>{};
    for (var i = 0; i < _order.length; i++) {
      values[_order[i]] = m.group(i + 1)!.trim();
    }
    final amount = num.tryParse(values['amount']!.replaceAll(',', ''));
    if (amount == null || amount <= 0) return null;
    final name = values['name']!.replaceAll(RegExp(r'\s+'), ' ');
    final txId = values['txid']!;
    if (name.isEmpty || txId.isEmpty) return null;
    return ParsedPayment(
      amount: amount.floor(),
      name: name,
      phone: values['phone']?.replaceAll(' ', ''),
      paidAt: values['datetime'] == null ? null : _kigaliToUtc(values['datetime']!),
      txId: txId,
    );
  }

  /// Builds a template from a sample message and the exact text the user
  /// confirmed for each field, e.g. {'amount': '6000', 'name': 'Xxx MUGABO', ...}.
  /// Anything between the fields that changes from message to message (like the
  /// balance) can be passed as 'skip'. Numbers and repeats of a field in the
  /// text between the fields are skipped too (see [_generalize]), so the
  /// template fits other drivers' messages, not just the sample's.
  factory SmsTemplate.fromSample(String sample, Map<String, String> fields) {
    final spans = <(int, int, String)>[];
    var searchFrom = 0;
    final ordered = fields.entries.toList()..sort((a, b) => sample.indexOf(a.value).compareTo(sample.indexOf(b.value)));
    for (final e in ordered) {
      final at = sample.indexOf(e.value, searchFrom);
      if (e.value.isEmpty || at < 0) throw ArgumentError('"${e.value}" is not in the sample');
      spans.add((at, at + e.value.length, e.key));
      searchFrom = at + e.value.length;
    }
    // Numbers are handled as {num}; repeats are text such as the name.
    final repeats = fields.values.where((v) => v.length >= 3 && RegExp('[A-Za-z]').hasMatch(v)).toList();
    final out = StringBuffer();
    var last = 0;
    for (final (start, end, field) in spans) {
      out.write(_generalize(sample.substring(last, start), repeats));
      out.write('{$field}');
      last = end;
    }
    out.write(_generalize(sample.substring(last), repeats));
    return SmsTemplate(out.toString());
  }

  /// Text between the fields, with what differs from one message to the next
  /// made into placeholders: numbers (an account id, a phone, a balance) into
  /// {num}, and repeats of a field's text (e.g. "Sender:XXX MUGABO" after the
  /// name) into {skip}. {num} only matches digits, so a field right before an
  /// unmarked number (a name, then the phone) still ends in the right place.
  static String _generalize(String literal, List<String> repeats) {
    var s = literal.replaceAll(RegExp(r'\d+'), '{num}');
    for (final v in repeats) {
      s = s.replaceAll(v.replaceAll(RegExp(r'\d+'), '{num}'), '{skip}');
    }
    return s.replaceAll(RegExp(r'(\{skip\})+'), '{skip}');
  }

  /// A message that looks like money received but doesn't fit the template:
  /// counted on the Reader phone so a wording change gets noticed.
  static bool looksLikeIncoming(String body) => RegExp(r'\breceived\b', caseSensitive: false).hasMatch(body);

  /// SMS times are Kigali wall-clock time (UTC+2).
  static DateTime _kigaliToUtc(String s) {
    final m = RegExp(r'(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?').firstMatch(s)!;
    int g(int i) => int.parse(m.group(i) ?? '0');
    return DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6)).subtract(const Duration(hours: 2));
  }
}

/// Every format a Reader tries, in order: the built-in ones, then any made with Fix.
class TemplateSet {
  TemplateSet(Iterable<SmsTemplate> templates) : templates = List.unmodifiable(_distinct(templates));

  /// The built-ins plus [custom] (a format made with Fix), if it isn't one of them.
  factory TemplateSet.withBuiltIns([SmsTemplate? custom]) => TemplateSet([...SmsTemplate.builtIns, ?custom]);

  final List<SmsTemplate> templates;

  /// The first template that reads [body], or null.
  SmsTemplate? match(String body) => templates.where((t) => t.parse(body) != null).firstOrNull;

  ParsedPayment? parse(String body) {
    for (final t in templates) {
      if (t.parse(body) case final p?) return p;
    }
    return null;
  }

  static List<SmsTemplate> _distinct(Iterable<SmsTemplate> all) {
    final seen = <String>{};
    return [for (final t in all) if (seen.add(t.regexSource)) t];
  }
}

class ParsedPayment {
  const ParsedPayment({required this.amount, required this.name, required this.txId, this.phone, this.paidAt});

  final int amount;
  final String name;
  final String txId;
  final String? phone;

  /// In UTC. Null if the template has no {datetime}; the phone's receive time is used then.
  final DateTime? paidAt;

  @override
  String toString() => 'ParsedPayment($amount, $name, $phone, $paidAt, $txId)';
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
