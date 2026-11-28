/// Best guesses for a money-received SMS that fits none of the Reader's
/// templates. Each field is looked for on its own, wherever it sits in the
/// message, so a changed wording still gives most of them.
///
/// Used only to fill in the Needs review form: a person checks every field
/// and picks the bike before anything is saved. Never creates a payment itself.
class FallbackFields {
  const FallbackFields({this.amount, this.name, this.phone, this.paidAt, this.txId});

  final int? amount;
  final String? name;
  final String? phone;

  /// In UTC (the SMS shows Kigali time).
  final DateTime? paidAt;
  final String? txId;

  /// True when everything a payment needs was found (it still needs a person to confirm it).
  bool get complete => amount != null && name != null && txId != null;

  static FallbackFields parse(String body) {
    final text = body.replaceAll(RegExp(r'\s+'), ' ');
    return FallbackFields(
      amount: _amount(text),
      name: _name(text),
      phone: _first(text, [RegExp(r'\(\s*([*0-9][*0-9 ]{2,})\s*\)')])?.replaceAll(' ', ''),
      paidAt: _paidAt(text),
      txId: _first(text, [
        RegExp(
          r'\b(?:Financial\s*Transaction\s*Id|FT\s*Id|Transaction\s*Id|TxId|Trans\.?\s*Id|Ref(?:erence)?(?:\s*No\.?)?)'
          r'\s*[:#]?\s*([A-Za-z0-9](?:[A-Za-z0-9./-]*[A-Za-z0-9])?)',
          caseSensitive: false,
        ),
      ]),
    );
  }

  /// The amount received: next to "received", else the first RWF amount that isn't the balance or a fee.
  static int? _amount(String text) {
    final money = r'([0-9][0-9,]*(?:\.[0-9]+)?)';
    final s = _first(text, [
      RegExp('received\\s*(?:RWF\\s*)?$money\\s*(?:RWF)?', caseSensitive: false),
      RegExp('(?<![0-9,.])(?<!balance\\s?:?\\s?)(?<!fee\\s?:?\\s?)$money\\s*RWF', caseSensitive: false),
    ]);
    final n = num.tryParse(s?.replaceAll(',', '') ?? '');
    return n == null || n <= 0 ? null : n.floor();
  }

  /// Who sent it: after "from", up to a bracket, a comma, "on your", "at" and a date, or the end of the sentence.
  static String? _name(String text) {
    final m = RegExp(
      r'\bfrom\s+(.+?)\s*(?:\(|,|\bon\s+your\b|\bat\s+\d{4}-|\.\s|$)',
      caseSensitive: false,
    ).firstMatch(text);
    final name = m?.group(1)?.trim();
    if (name == null || name.isEmpty || RegExp(r'^\d').hasMatch(name)) return null;
    return name;
  }

  /// "2026-11-27 20:27:03" in Kigali time, as UTC.
  static DateTime? _paidAt(String text) {
    final m = RegExp(r'(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?').firstMatch(text);
    if (m == null) return null;
    int g(int i) => int.parse(m.group(i) ?? '0');
    return DateTime.utc(g(1), g(2), g(3), g(4), g(5), g(6)).subtract(const Duration(hours: 2));
  }

  static String? _first(String text, List<RegExp> patterns) {
    for (final p in patterns) {
      final v = p.firstMatch(text)?.group(1)?.trim();
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }
}
