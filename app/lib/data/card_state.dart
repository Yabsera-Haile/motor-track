import '../format.dart';
import 'excuses.dart';
import 'models.dart';

enum Tone { ok, warn, bad, mute }

enum CardKind { paid, partial, unpaid, rest, excused, nothingDue, inactive }

/// What a vehicle card says right now: the pill ("Partial · 3,000 of 6,000")
/// and the line under it ("3,000 left to pay today").
class CardState {
  const CardState(this.kind, this.label, this.detail, this.note, this.tone, this.noteTone);

  final CardKind kind;
  final String label;
  final String detail;
  final String note;
  final Tone tone;
  final Tone noteTone;
}

/// [now] is Kigali wall-clock time (as kigaliNow() gives it); only its
/// date and clock fields are used to decide whether the deadline has passed.
/// [grace] is the Day missed time after midnight (TeamSettings.grace): until
/// then an unpaid yesterday is late but not arrears yet, so it shows in amber.
CardState describeCard(
  Vehicle v,
  VehicleToday? t, {
  required String deadline,
  DateTime? today,
  DateTime? now,
  Duration grace = const Duration(hours: 7),
}) {
  today ??= kigaliToday();
  now ??= kigaliNow();
  // Compare clock readings, not moments: kigaliNow() is a UTC DateTime that
  // reads as Kigali time, while dates are plain local dates. Building both
  // the same way keeps the phone's own time zone out of it.
  final nowAt = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute, now.second);
  final cutoff = DateTime.utc(today.year, today.month, today.day).add(grace);
  // All that is owed is yesterday's, and its Day missed time hasn't come: late, not arrears.
  final yesterday = DateTime(today.year, today.month, today.day - 1);
  final inGrace = t != null && t.overdue > 0 && t.oldestUnpaid == yesterday && nowAt.isBefore(cutoff);
  final owesTone = inGrace ? Tone.warn : Tone.bad;
  final dueByCutoff =
      ' · due by ${cutoff.hour.toString().padLeft(2, '0')}:${cutoff.minute.toString().padLeft(2, '0')} (late)';
  if (!v.isActive) {
    return const CardState(
      CardKind.inactive,
      'Inactive',
      '',
      'Switched off · no dues, no alerts',
      Tone.mute,
      Tone.mute,
    );
  }
  if (t == null || t.currentKind == null) {
    if (t != null && t.overdue > 0) {
      return CardState(
        CardKind.unpaid,
        'Owes',
        rwf(t.overdue),
        inGrace ? '${shortDate(t.oldestUnpaid!)}$dueByCutoff' : 'Unpaid since ${shortDate(t.oldestUnpaid!)}',
        owesTone,
        owesTone,
      );
    }
    final starts = v.startDate.isAfter(today) ? 'starts ${shortDate(v.startDate)}' : 'nothing due now';
    return CardState(CardKind.nothingDue, 'Nothing due', starts, 'Nothing owed', Tone.mute, Tone.mute);
  }

  final owes = t.overdue > 0
      ? 'Also owes ${rwf(t.overdue)} from ${shortDate(t.oldestUnpaid!)}${inGrace ? dueByCutoff : ''}'
      : null;

  // Excused by the owner: owes nothing today. Older arrears still show.
  if (t.currentKind == 'excused') {
    final kind = ExcuseKind.fromDb(t.currentExcuseKind);
    return CardState(
      CardKind.excused,
      'Excused',
      ExcuseReason.fromDb(t.currentExcuseReason).label,
      owes ??
          (kind == ExcuseKind.postponed ? 'Postponed: owed at the end of the ownership plan' : 'Nothing owed today'),
      Tone.mute,
      owes != null ? owesTone : Tone.mute,
    );
  }

  if (t.currentKind == 'rest') {
    if (owes != null) {
      return CardState(
        CardKind.unpaid,
        'Rest day',
        'owes ${rwf(t.overdue)}',
        inGrace ? '${shortDate(t.oldestUnpaid!)}$dueByCutoff' : 'Unpaid since ${shortDate(t.oldestUnpaid!)}',
        owesTone,
        owesTone,
      );
    }
    return CardState(
      CardKind.rest,
      'Rest day',
      'no payment expected',
      t.credit > 0 ? '${rwf(t.credit)} credit' : 'Nothing owed',
      Tone.mute,
      Tone.mute,
    );
  }

  final leftNow = t.currentDue - t.currentPaid;
  if (t.overdue + leftNow == 0) {
    final detail = t.sentToday > 0 && t.lastPaidAt != null
        ? '${rwf(t.sentToday)} at ${kigaliTime(t.lastPaidAt!)}'
        : 'paid ahead';
    final note = t.credit > 0 ? '${rwf(t.credit)} credit for the next days' : 'Nothing owed';
    return CardState(CardKind.paid, 'Paid', detail, note, Tone.ok, Tone.mute);
  }

  final detail = '${rwf(t.currentPaid)} of ${rwf(t.currentDue)}';
  final wentToOlder = t.sentToday > t.currentPaid
      ? '${rwf(t.sentToday)} sent ${v.periodWord} went to earlier days first'
      : null;

  // "Partial" only when part of the current amount is paid. Money that all
  // went to earlier days (yesterday, before its Day missed time) leaves today
  // "Not paid yet", with a note saying so.
  if (t.currentPaid > 0) {
    return CardState(
      CardKind.partial,
      'Partial',
      detail,
      owes ?? wentToOlder ?? '${rwf(leftNow)} left to pay ${v.periodWord}',
      Tone.warn,
      owes != null ? owesTone : Tone.warn,
    );
  }

  final [h, m] = deadline.split(':').map(int.parse).toList();
  final dueDay = t.currentDueDate!;
  final late = !nowAt.isBefore(DateTime.utc(dueDay.year, dueDay.month, dueDay.day, h, m));
  final dueLine = late
      ? 'Not paid by $deadline'
      : v.frequency == Frequency.daily
      ? 'Due by $deadline'
      : 'Due ${shortDate(dueDay)} by $deadline';
  // Grey until the deadline; red once it has passed or there are arrears.
  // Yesterday still before its Day missed time is amber.
  final tone = late ? Tone.bad : (owes != null ? owesTone : Tone.mute);
  final note = wentToOlder == null
      ? owes ?? dueLine
      : owes == null
      ? wentToOlder
      : '$wentToOlder. $owes';
  return CardState(CardKind.unpaid, 'Not paid yet', detail, note, tone, owes != null ? owesTone : tone);
}

/// A bike on the Home "Not paid" list: switched on, and today unpaid or only partly paid.
/// Its card shows a Call button.
bool isNotPaidYet(Vehicle v, CardKind kind) => v.isActive && (kind == CardKind.unpaid || kind == CardKind.partial);

/// One square in the "last 7 days" strip.
enum DayCell { ok, late, part, miss, missPaid, rest, excused, due, none, future }

List<DayCell> lastSevenDays(List<DueDay> dues, DateTime today) {
  final byDate = {for (final d in dues) d.dueDate: d};
  return List.generate(7, (i) {
    final day = today.subtract(Duration(days: 6 - i));
    final d = byDate[day];
    return d == null ? DayCell.none : dayCell(d.status, paidLater: d.paidLaterAt != null);
  });
}

/// The square for a status. [paidLater]: a missed day paid in full after its Day
/// missed time ("Missed · paid …", red outline); a missed day still owed is solid red.
DayCell dayCell(DueStatus s, {bool paidLater = false}) => switch (s) {
  DueStatus.onTime => DayCell.ok,
  DueStatus.late => DayCell.late,
  DueStatus.partial || DueStatus.partialOpen => DayCell.part,
  DueStatus.missed => paidLater ? DayCell.missPaid : DayCell.miss,
  DueStatus.open => DayCell.due,
  DueStatus.rest => DayCell.rest,
  DueStatus.excused || DueStatus.writtenOff => DayCell.excused,
};

/// The numbers at the top of Home.
class TodaySummary {
  const TodaySummary({
    required this.collected,
    required this.expected,
    required this.paidAmount,
    required this.partialAmount,
    required this.paidCount,
    required this.partialCount,
    required this.notYetCount,
  });

  final int collected;
  final int expected;
  final int paidAmount;
  final int partialAmount;
  final int paidCount;
  final int partialCount;
  final int notYetCount;

  static TodaySummary of(List<Vehicle> vehicles, Map<String, VehicleToday> today, String deadline, DateTime day) {
    var collected = 0, expected = 0, paidAmount = 0, partialAmount = 0, paid = 0, partial = 0, notYet = 0;
    for (final v in vehicles) {
      final t = today[v.id];
      if (t == null) continue;
      // Everything received today on the bike, a former driver's money too (= the Payments page).
      collected += t.receivedToday;
      if (!v.isActive || t.currentKind != 'due' || t.currentDueDate != day) continue;
      expected += t.currentDue;
      switch (describeCard(v, t, deadline: deadline, today: day).kind) {
        case CardKind.paid:
          paid++;
          paidAmount += t.currentDue;
        case CardKind.partial:
          partial++;
          partialAmount += t.currentPaid;
        default:
          notYet++;
      }
    }
    return TodaySummary(
      collected: collected,
      expected: expected,
      paidAmount: paidAmount,
      partialAmount: partialAmount,
      paidCount: paid,
      partialCount: partial,
      notYetCount: notYet,
    );
  }
}
