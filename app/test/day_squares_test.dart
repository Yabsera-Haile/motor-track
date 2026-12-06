import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motor_track/data/card_state.dart';
import 'package:motor_track/theme.dart';
import 'package:motor_track/ui/day_squares.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (la > lb ? la + 0.05 : lb + 0.05) / (la > lb ? lb + 0.05 : la + 0.05);
}

void main() {
  test('solid = a result; outline only = nothing paid yet', () {
    for (final c in [DayCell.ok, DayCell.late, DayCell.missPaid]) {
      expect(dayLook(c).line, isNull, reason: '$c is a solid square');
    }
    for (final c in [DayCell.due, DayCell.none]) {
      expect(dayLook(c).fill, Palette.surface, reason: '$c is outline only');
      expect(dayLook(c).line, isNotNull);
    }
  });

  test('missed (unpaid) is light red in a vibrant red outline, a little bolder than the others', () {
    final l = dayLook(DayCell.miss);
    expect(l.fill, Palette.missedFill);
    expect(l.line, Palette.missedLine);
    expect(l.number, Palette.bad);
    final b = dayDecoration(DayCell.miss, radius: 8).border! as Border;
    expect(b.top.color, Palette.missedLine);
    expect(b.top.width, 2.0);
    // The outline stands out from the light red inside and from the white page.
    expect(_contrast(Palette.missedLine, Palette.missedFill), greaterThan(2.5));
    expect(_contrast(Palette.missedLine, Palette.surface), greaterThan(3.5));
  });

  test('paid after cutoff is solid rust, easy to tell from missed and from late', () {
    expect(dayLook(DayCell.missPaid).fill, Palette.paidAfterCutoff);
    expect(dayLook(DayCell.missPaid).line, isNull);
    expect(_contrast(Palette.paidAfterCutoff, Palette.missedFill), greaterThan(4.5));
    expect(_contrast(Palette.paidAfterCutoff, Palette.late), greaterThan(3));
  });

  test('every day number is readable on its square (WCAG AA 4.5:1)', () {
    for (final c in DayCell.values) {
      final l = dayLook(c);
      expect(_contrast(l.fill, l.number), greaterThanOrEqualTo(4.5), reason: '$c');
    }
  });

  test('a partly paid day with a number on it is pale amber, not split through the number', () {
    expect(dayDecoration(DayCell.part, radius: 8).gradient, isNotNull);
    final numbered = dayDecoration(DayCell.part, radius: 8, numbered: true);
    expect(numbered.gradient, isNull);
    expect(numbered.color, Palette.warnBg);
    expect(_contrast(Palette.warnBg, dayLook(DayCell.part).number), greaterThanOrEqualTo(4.5));
  });

  test('legend order: green, amber, rust, red, then the rest; "Paid after cutoff"', () {
    expect(dayLabels.keys.take(4), [DayCell.ok, DayCell.late, DayCell.missPaid, DayCell.miss]);
    expect(dayLabels[DayCell.missPaid], 'Paid after cutoff');
  });

  testWidgets('the legend lists only the kinds of day shown, Excused included when there', (t) async {
    await t.pumpWidget(const MaterialApp(home: DayLegend(shown: {DayCell.ok, DayCell.excused, DayCell.future})));
    expect(find.text('On time'), findsOneWidget);
    expect(find.text('Excused'), findsOneWidget);
    expect(find.text('Nothing due'), findsOneWidget, reason: 'future days look like nothing due');
    expect(find.text('Missed'), findsNothing);
  });
}
