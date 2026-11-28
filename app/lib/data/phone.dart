/// Phone numbers, stored as +250… since 0.8.2.
///
/// Drivers' numbers used to be saved as typed (0788 123 456, 250788123456,
/// …). The app now saves them as +250 followed by the 9 national digits, and
/// reads any of the old forms the same way, so older rows still call and
/// match correctly before anyone edits them.
library;

/// [raw] as +250XXXXXXXXX (or + country code and number, for a foreign number written
/// with + or 00), or null if it isn't a usable phone number.
String? normalizePhone(String raw) {
  var s = raw.trim().replaceAll(RegExp(r'[\s\-.()/]'), '');
  if (s.isEmpty) return null;
  if (s.startsWith('00')) s = '+${s.substring(2)}';
  final plus = s.startsWith('+');
  final d = plus ? s.substring(1) : s;
  if (!RegExp(r'^\d+$').hasMatch(d)) return null;
  if (d.startsWith('250')) return d.length == 12 ? '+$d' : null;
  if (plus) return d.length >= 8 && d.length <= 15 ? '+$d' : null;
  // Rwandan, written nationally: 0788123456 or 788123456.
  if (d.length == 10 && d.startsWith('0')) return '+250${d.substring(1)}';
  if (d.length == 9 && !d.startsWith('0')) return '+250$d';
  return null;
}

/// For the screen: "+250 788 123 456". Anything else as stored.
String displayPhone(String stored) {
  final n = normalizePhone(stored);
  if (n == null || !n.startsWith('+250')) return n ?? stored.trim();
  final d = n.substring(4);
  return '+250 ${d.substring(0, 3)} ${d.substring(3, 6)} ${d.substring(6)}';
}

/// True when [query] (some digits a person typed) appears in [stored],
/// whichever way either is written: "0788", "788" and "250788" all find +250788….
bool phoneMatches(String stored, String query) {
  final q = query.replaceAll(RegExp(r'\D'), '');
  if (q.length < 3) return false;
  final n = normalizePhone(stored);
  final forms = <String>{
    stored.replaceAll(RegExp(r'\D'), ''),
    if (n != null) n.substring(1),
    if (n != null && n.startsWith('+250')) '0${n.substring(4)}',
  };
  return forms.any((f) => f.contains(q));
}
