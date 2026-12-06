// How a day looks everywhere a day is drawn as a square: the vehicle page, the
// home cards, the reports, the manager screens and the website. Solid fill = a
// result; light red in a red outline = missed; outline only on white = nothing
// paid yet (due, or nothing due).
// Shared with the website, so it must not import repo/reader/push code.
import 'package:flutter/material.dart';

import '../data/card_state.dart';
import '../theme.dart';

/// Fill, day-number colour and outline (null: none) of a day.
typedef DayLook = ({Color fill, Color number, Color? line});

DayLook dayLook(DayCell c) => switch (c) {
  DayCell.ok => (fill: Palette.ok, number: Colors.white, line: null),
  DayCell.late => (fill: Palette.late, number: Palette.ink, line: null),
  DayCell.missPaid => (fill: Palette.paidAfterCutoff, number: Colors.white, line: null),
  DayCell.miss => (fill: Palette.missedFill, number: Palette.bad, line: Palette.missedLine),
  // Half amber, half white (see [dayDecoration]).
  DayCell.part => (fill: Palette.late, number: Palette.ink, line: Palette.lateLine),
  DayCell.excused => (fill: Palette.excused, number: Palette.excusedInk, line: Palette.excusedInk),
  DayCell.rest => (fill: Palette.rest, number: Palette.ink2, line: null),
  DayCell.due => (fill: Palette.surface, number: Palette.ink, line: Palette.ink),
  DayCell.none || DayCell.future => (fill: Palette.surface, number: Palette.ink3, line: Palette.control),
};

/// The legend's words, in the legend's order: green → amber → rust → red, then the rest.
const dayLabels = <DayCell, String>{
  DayCell.ok: 'On time',
  DayCell.late: 'Paid late',
  DayCell.missPaid: 'Paid after cutoff',
  DayCell.miss: 'Missed',
  DayCell.part: 'Partly paid',
  DayCell.excused: 'Excused',
  DayCell.rest: 'Rest day',
  DayCell.due: 'Due, not yet paid',
  DayCell.none: 'Nothing due',
};

/// A day square's box. [lineWidth] for the outlined kinds (the excused outline stays thin).
/// [numbered]: a day number sits on it, so a partly paid day gets a pale amber fill
/// instead of the half-and-half one (the split would cut through the number).
BoxDecoration dayDecoration(DayCell c, {required double radius, double lineWidth = 1.5, bool numbered = false}) {
  final l = dayLook(c);
  final half = c == DayCell.part && !numbered;
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    color: half ? null : (c == DayCell.part ? Palette.warnBg : l.fill),
    gradient: half
        ? const LinearGradient(
            colors: [Palette.late, Palette.late, Palette.surface, Palette.surface],
            stops: [0, 0.5, 0.5, 1],
          )
        : null,
    border: l.line == null
        ? null
        // The excused outline stays thin; the missed one is a little bolder so it stands out.
        : Border.all(
            color: l.line!,
            width: switch (c) {
              DayCell.excused => 1,
              DayCell.miss => lineWidth + 0.5,
              _ => lineWidth,
            },
          ),
  );
}

/// The key under a calendar: only the kinds of day that appear in it ([shown]),
/// in the order of [dayLabels]. [labels] overrides a word, e.g. "Due today".
class DayLegend extends StatelessWidget {
  const DayLegend({super.key, required this.shown, this.labels = const {}});
  final Set<DayCell> shown;
  final Map<DayCell, String> labels;

  @override
  Widget build(BuildContext context) {
    final has = {for (final c in shown) c == DayCell.future ? DayCell.none : c};
    return Wrap(
      spacing: 14,
      runSpacing: 8,
      children: [
        for (final MapEntry(key: cell, value: text) in dayLabels.entries)
          if (has.contains(cell))
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(width: 12, height: 12, decoration: dayDecoration(cell, radius: 3)),
                const SizedBox(width: 6),
                Text(
                  labels[cell] ?? text,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Palette.ink2),
                ),
              ],
            ),
      ],
    );
  }
}
