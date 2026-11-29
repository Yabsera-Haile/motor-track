// The Home line about the team's Readers: one entry per Reader phone, so a
// quiet phone can't hide behind the other one checking in.
import 'models.dart';

/// One Reader phone on the Home line.
class ReaderEntry {
  const ReaderEntry({required this.name, required this.minutes, required this.quiet});

  final String name;

  /// Minutes since it last checked; null if it never has.
  final int? minutes;

  /// Silent for at least the "Reader offline alert" time (Settings): shown red.
  /// The phone quiet longest is the first to turn red.
  final bool quiet;

  /// "2 min", "7 h", "just now", "never".
  String get ago => switch (minutes) {
    null => 'never',
    < 1 => 'just now',
    < 60 => '$minutes min',
    _ => '${minutes! ~/ 60} h',
  };
}

/// Every Reader phone, by name, for "Readers: Aline 2 min · Bob 7 h".
/// [silenceHours] is TeamSettings.readerSilenceHours (the "Reader offline alert").
List<ReaderEntry> readerEntries(
  List<Device> devices,
  String Function(String? memberId) memberName, {
  required DateTime now,
  required int silenceHours,
}) {
  final readers = devices.where((d) => d.isReader).toList();
  int? minutesOf(Device d) => d.lastCheckedAt == null ? null : now.difference(d.lastCheckedAt!).inMinutes;
  // Never checked counts as the longest quiet.
  int quietness(Device d) => minutesOf(d) ?? 1 << 30;
  return [
    for (final d in readers)
      ReaderEntry(name: memberName(d.memberId), minutes: minutesOf(d), quiet: quietness(d) >= silenceHours * 60),
  ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// The whole line as text (the screen colours each entry).
String readerLineText(List<ReaderEntry> entries) => entries.isEmpty
    ? 'No Reader set up'
    : '${entries.length == 1 ? 'Reader' : 'Readers'}: ${entries.map((e) => '${e.name} ${e.ago}').join(' · ')}';
