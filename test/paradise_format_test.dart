// R-332 display-format tests: Persian digits, the ٬ (U+066C)
// thousands separator, the ٫ (U+066B) decimal separator in
// compact prices, the unit always after the amount, and the
// binding money rule (Rial stored, Toman truncated toward zero,
// never rounded) in every format.
import 'package:flutter_test/flutter_test.dart';
import 'package:paradise/ui/paradise_format.dart';

void main() {
  group('formatToman (R-332 separators)', () {
    test('thousands separator is U+066C, never a Latin comma', () {
      final text = formatToman(24590590);
      expect(text, '۲٬۴۵۹٬۰۵۹');
      expect(text.contains(','), isFalse);
      expect(text.contains('\u066c'), isTrue);
    });

    test('unit always follows the amount', () {
      expect(formatTomanWithUnit(24590590), '۲٬۴۵۹٬۰۵۹ تومان');
      expect(formatTomanWithUnit(-990000), '\u200e−۹۹٬۰۰۰ تومان');
    });

    test('negative sign is adjacent to the number; sub-Toman is ۰', () {
      expect(formatToman(-990000), '\u200e−۹۹٬۰۰۰');
      expect(formatToman(-9), '۰');
      expect(formatToman(9), '۰');
    });

    test('truncates toward zero, never rounds', () {
      expect(formatToman(19), '۱');
      expect(formatToman(-19), '\u200e−۱');
      expect(formatToman(99999999), '۹٬۹۹۹٬۹۹۹');
    });

    test('formatWholeNumberFa groups whole display equivalents', () {
      expect(formatWholeNumberFa(3821), '۳٬۸۲۱');
      expect(formatWholeNumberFa(0), '۰');
      expect(formatWholeNumberFa(-1234567), '\u200e−۱٬۲۳۴٬۵۶۷');
    });

    test('formatRial groups with the same separator', () {
      expect(formatRial(1234567), '۱٬۲۳۴٬۵۶۷ ریال');
      expect(formatRial(-1234567), '\u200e−۱٬۲۳۴٬۵۶۷ ریال');
    });
  });

  group('formatCompactToman (R-332 compact prices)', () {
    test('billions with the ٫ decimal separator', () {
      // 3,850,000,000 Toman.
      expect(formatCompactToman(38500000000), '۳٫۸۵ میلیارد تومان');
      expect(formatCompactToman(38500000000).contains('\u066b'), isTrue);
    });

    test('millions, whole and fractional', () {
      expect(formatCompactToman(180000000), '۱۸ میلیون تومان');
      expect(formatCompactToman(185000000), '۱۸٫۵ میلیون تومان');
    });

    test('per-month rent suffix', () {
      expect(
        formatCompactToman(180000000, perMonth: true),
        '۱۸ میلیون تومان / ماه',
      );
    });

    test('thousands and small amounts', () {
      expect(formatCompactToman(4500000), '۴۵۰ هزار تومان');
      expect(formatCompactToman(9990), '۹۹۹ تومان');
      expect(formatCompactToman(0), '۰ تومان');
    });

    test('fraction truncates toward zero, never rounds', () {
      // 3,859,999,999 Toman is 3.859... billion: ۳٫۸۵, not ۳٫۸۶.
      expect(formatCompactToman(38599999990), '۳٫۸۵ میلیارد تومان');
      // 18,999,999 Toman is 18.999... million: ۱۸٫۹۹, not ۱۹.
      expect(formatCompactToman(189999990), '۱۸٫۹۹ میلیون تومان');
    });

    test('negative and sub-Toman amounts', () {
      expect(formatCompactToman(-180000000), '\u200e−۱۸ میلیون تومان');
      expect(formatCompactToman(-5), '۰ تومان');
    });
  });
}
