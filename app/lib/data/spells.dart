// Who drove a bike in a report's period (one entry per assignment), and the
// words a report card uses for them. Shared by the owner's reports, the
// manager's phone screens and the website, so it holds names and dates only.
import 'package:intl/intl.dart';

import '../format.dart';

enum SpellState { current, former, upcoming }

SpellState spellStateFromDb(String? s) => switch (s) {
  'former' => SpellState.former,
  'upcoming' => SpellState.upcoming,
  _ => SpellState.current,
};

final _dayMonth = DateFormat('d MMM', 'en_US');

/// "27 Oct"
String dayMonth(DateTime d) => _dayMonth.format(d);

/// "27 Oct – 29 Nov"
String dayRange(DateTime from, DateTime to) => from == to ? dayMonth(from) : '${dayMonth(from)} – ${dayMonth(to)}';

/// One driver's time on a bike, as a report sees it.
class ReportSpell {
  const ReportSpell({
    required this.assignmentId,
    required this.driverName,
    required this.startDate,
    required this.state,
    this.driverId,
    this.endDate,
    this.shownFrom,
    this.shownTo,
    this.owesOnly = false,
    this.owesDays = 0,
    this.owesOldest,
    this.owesAmount,
  });

  final String assignmentId;
  final String? driverId;
  final String driverName;

  /// His whole time on the bike. [endDate] null: still on it.
  final DateTime startDate;
  final DateTime? endDate;

  /// His days inside the period; null when he had none there (he starts
  /// later, or only paid back money in the period).
  final DateTime? shownFrom;
  final DateTime? shownTo;
  final SpellState state;

  /// A former driver listed only because he still owed at the period's end
  /// (no days and no money in it).
  final bool owesOnly;

  /// What he owed at the period's end: days, the oldest, and the amount
  /// (null for managers, who never see amounts).
  final int owesDays;
  final DateTime? owesOldest;
  final int? owesAmount;

  bool get hasDays => shownFrom != null;
  bool get isCurrent => state == SpellState.current;
  bool get isFormer => state == SpellState.former;

  /// "current", "former" or "next".
  String get tag => switch (state) {
    SpellState.current => 'current',
    SpellState.former => 'former',
    SpellState.upcoming => 'next',
  };

  /// His dates on a driver row: clipped to the period, or why he has no days in it.
  String datesText(DateTime today) {
    if (shownFrom != null) return dayRange(shownFrom!, shownTo!);
    if (owesOnly) return droveText;
    if (startDate.isAfter(today)) return 'Starts ${dayMonth(startDate)} · no days yet';
    return 'No days in this period';
  }

  /// His whole time on the bike: "27 Oct – 29 Nov", "Since 12 Nov", "Starts 7 Dec".
  String spanText(DateTime today) => endDate != null
      ? dayRange(startDate, endDate!)
      : startDate.isAfter(today)
      ? 'Starts ${dayMonth(startDate)}'
      : 'Since ${dayMonth(startDate)}';

  /// "Drove 27 Oct – 29 Nov": his whole time on the bike (for a former driver).
  String get droveText => 'Drove ${dayRange(startDate, endDate ?? startDate)}';

  factory ReportSpell.fromJson(Map<String, dynamic> j) => ReportSpell(
    assignmentId: j['assignment_id'] as String,
    driverId: j['driver_id'] as String?,
    driverName: (j['name'] ?? j['driver_name']) as String,
    startDate: parseDate(j['start_date'] as String),
    endDate: j['end_date'] == null ? null : parseDate(j['end_date'] as String),
    shownFrom: j['shown_from'] == null ? null : parseDate(j['shown_from'] as String),
    shownTo: j['shown_to'] == null ? null : parseDate(j['shown_to'] as String),
    state: spellStateFromDb(j['state'] as String?),
    owesOnly: j['owes_only'] as bool? ?? false,
    owesDays: (j['owes_days'] as num?)?.toInt() ?? 0,
    owesOldest: j['owes_oldest'] == null ? null : parseDate(j['owes_oldest'] as String),
    owesAmount: (j['owes_amount'] as num?)?.toInt(),
  );
}

/// "still owes 6,000 RWF · 1 day (Tue 24 Nov)", or for managers ([amounts]
/// false) "still owes 1 day (Tue 24 Nov)"; several days: "3 days (since Tue 24 Nov)".
/// Null when he owed nothing. [capital]: it starts a line ("Still owes …").
String? stillOwesText(ReportSpell s, {required bool amounts, bool capital = false}) {
  if (s.owesDays <= 0) return null;
  final when = s.owesOldest == null
      ? ''
      : s.owesDays == 1
      ? ' (${shortDate(s.owesOldest!)})'
      : ' (since ${shortDate(s.owesOldest!)})';
  final days = '${s.owesDays} ${s.owesDays == 1 ? 'day' : 'days'}$when';
  final owes = capital ? 'Still owes' : 'still owes';
  return amounts && s.owesAmount != null ? '$owes ${rwf(s.owesAmount!)} RWF · $days' : '$owes $days';
}

/// The top of a bike's card in a report. [spells] are the drivers in the
/// period, newest first; [currentDriver] who drives it now (null: nobody).
class SpellHeader {
  const SpellHeader({required this.title, this.tag, this.line});

  /// "TD 912 S · Didier", or just the plate when several drivers drove it.
  final String title;

  /// "former" next to the title, for one driver who has left.
  final String? tag;

  /// "Drove 27 Oct – 29 Nov · now Jean", "2 drivers in this period", "No driver now".
  final String? line;

  /// A former driver listed only for what he still owes isn't one of the period's drivers here.
  factory SpellHeader.of(String plate, List<ReportSpell> all, String? currentDriver) {
    final spells = [
      for (final s in all)
        if (!s.owesOnly) s,
    ];
    final now = currentDriver == null || currentDriver.isEmpty ? 'No driver now' : 'now $currentDriver';
    if (spells.length >= 2) return SpellHeader(title: plate, line: '${spells.length} drivers in this period');
    if (spells.isEmpty) {
      return SpellHeader(
        title: plate,
        line: currentDriver == null || currentDriver.isEmpty ? 'No driver now' : 'Now $currentDriver',
      );
    }
    final s = spells.single;
    if (s.isCurrent) {
      return SpellHeader(
        title: '$plate · ${s.driverName}',
        line: s.hasDays ? null : 'Starts ${dayMonth(s.startDate)} · no days yet',
      );
    }
    if (s.isFormer) return SpellHeader(title: '$plate · ${s.driverName}', tag: 'former', line: '${s.droveText} · $now');
    return SpellHeader(title: '$plate · ${s.driverName}', tag: s.tag, line: 'Starts ${dayMonth(s.startDate)} · $now');
  }
}

/// Under a bike's calendar squares when several drivers drove it in the period,
/// oldest first: ["Didier until 29 Nov", "Alice from 7 Dec"].
List<String> calendarDriverLines(Iterable<ReportSpell> spells) => [
  for (final s in spells.where((s) => !s.owesOnly).toList()..sort((a, b) => a.startDate.compareTo(b.startDate)))
    s.endDate != null
        ? '${s.driverName} until ${dayMonth(s.endDate!)}'
        : '${s.driverName} from ${dayMonth(s.startDate)}',
];
