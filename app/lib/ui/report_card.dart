// Pieces of a bike's card in a report, split by the drivers of the period.
// Shared by the owner's reports, the manager's phone screens and the website:
// it must not import repo/reader/push code.
import 'package:flutter/material.dart';

import '../data/manager.dart' show ManagerWeek;
import '../data/spells.dart';
import '../format.dart';
import '../theme.dart';

/// Bar colours per driver: the current driver dark, former ones lighter (same shade in every period).
Map<String, Color> spellShades(List<ReportSpell> spells) {
  const lighter = [Color(0xFF8A929E), Color(0xFFB8BEC7), Color(0xFFD3D7DD)];
  final others = spells.where((s) => !s.isCurrent).toList();
  return {
    for (final s in spells)
      s.assignmentId: s.isCurrent ? Palette.ink : lighter[others.indexOf(s).clamp(0, lighter.length - 1)],
  };
}

/// "former", "current" or "next", in a small box.
class SpellTag extends StatelessWidget {
  const SpellTag(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: text == 'current' ? Palette.okBg : Palette.muteBg,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: text == 'current' ? Palette.ok : Palette.ink2),
    ),
  );
}

/// The card's title: "PLATE · Driver" (+ tag), or "PLATE", and the line under it.
class SpellTitle extends StatelessWidget {
  const SpellTitle({super.key, required this.header, this.switchedOff = false, this.trailing, this.titleSize = 15});
  final SpellHeader header;
  final bool switchedOff;
  final Widget? trailing;
  final double titleSize;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          // The title and its tag take what is left, so [trailing] always sits at the right edge.
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    '${header.title}${switchedOff ? ' (off)' : ''}',
                    style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w700),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (header.tag != null) ...[const SizedBox(width: 8), SpellTag(header.tag!)],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
      if (header.line != null) ...[
        const SizedBox(height: 2),
        Text(header.line!, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
      ],
    ],
  );
}

/// A figure on a card: big value, small label.
class ReportFigure extends StatelessWidget {
  const ReportFigure(this.label, this.value, {super.key, this.bad = false, this.size = 18});
  final String label;
  final String value;
  final bool bad;
  final double size;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w700,
            fontFeatures: tabular,
            color: bad ? Palette.bad : Palette.ink,
          ),
        ),
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
      ],
    ),
  );
}

String pctOrDash(int? p) => p == null ? '–' : '$p%';

/// One driver of the bike in the period: name, tag, dates, and his own figures.
class SpellRow extends StatelessWidget {
  const SpellRow({super.key, required this.spell, required this.today, required this.figures, this.note, this.shade});
  final ReportSpell spell;
  final DateTime today;

  /// (label, value, bad). Empty: he has no days in the period.
  final List<(String, String, bool)> figures;

  /// A line under the figures (an owner's amounts).
  final String? note;

  /// His colour in the bars, as a dot by his name.
  final Color? shade;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(top: 10, bottom: 10),
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: Palette.divider)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (shade != null) ...[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: shade, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Text(
                spell.driverName,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            SpellTag(spell.tag),
          ],
        ),
        const SizedBox(height: 2),
        Text(spell.datesText(today), style: const TextStyle(fontSize: 12, color: Palette.ink2)),
        if (figures.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(children: [for (final (l, v, bad) in figures) ReportFigure(l, v, bad: bad, size: 15)]),
        ],
        if (note != null) ...[
          const SizedBox(height: 4),
          Text(note!, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
        ],
      ],
    ),
  );
}

/// Collected, week by week: each bar stacked by the drivers whose days it
/// covers (current dark, earlier ones lighter); idle weeks are empty slots.
class StackedWeekBars extends StatelessWidget {
  const StackedWeekBars({super.key, required this.weeks, required this.spells});
  final List<ManagerWeek> weeks;
  final List<ReportSpell> spells;

  @override
  Widget build(BuildContext context) {
    final shades = spellShades(spells);
    final names = {for (final s in spells) s.assignmentId: s.driverName};
    final shown = {
      for (final w in weeks)
        for (final (id, _) in w.parts) id,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Collected, week by week', style: TextStyle(fontSize: 12, color: Palette.ink2)),
        const SizedBox(height: 6),
        SizedBox(
          height: 56,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final w in weeks)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Tooltip(
                      message: w.idle
                          ? '${shortDate(w.week)}: nothing due'
                          : '${shortDate(w.week)}: ${pctOrDash(w.collectionPct)}',
                      child: w.idle
                          ? Container(
                              height: 6,
                              decoration: BoxDecoration(
                                border: Border.all(color: Palette.control),
                                borderRadius: BorderRadius.circular(3),
                              ),
                            )
                          : _Bar(week: w, shades: shades),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (spells.length > 1 && shown.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final s in spells)
                if (shown.contains(s.assignmentId))
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: shades[s.assignmentId],
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(names[s.assignmentId]!, style: const TextStyle(fontSize: 12, color: Palette.ink2)),
                    ],
                  ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      border: Border.all(color: Palette.control),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 5),
                  const Text('Nothing due', style: TextStyle(fontSize: 12, color: Palette.ink2)),
                ],
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.week, required this.shades});
  final ManagerWeek week;
  final Map<String, Color> shades;

  @override
  Widget build(BuildContext context) {
    double h(int p) => 44 * (p.clamp(0, 100) / 100);
    final parts = week.parts.where((p) => p.$2 > 0).toList();
    // Older servers send no parts: one dark bar.
    if (parts.isEmpty) {
      return Container(
        height: 6 + h(week.collectionPct ?? 0),
        decoration: BoxDecoration(color: Palette.ink, borderRadius: BorderRadius.circular(3)),
      );
    }
    // Oldest driver at the bottom, newest on top; the bottom part carries the 6 px base.
    // Over 100% (credit) is cut at the top of the chart.
    var used = 0;
    final heights = <(String, double)>[];
    for (final (id, p) in parts.reversed) {
      final take = p.clamp(0, 100 - used);
      used += take;
      heights.add((id, (heights.isEmpty ? 6 : 0) + h(take)));
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, height) in heights.reversed) Container(height: height, color: shades[id] ?? Palette.ink),
        ],
      ),
    );
  }
}
