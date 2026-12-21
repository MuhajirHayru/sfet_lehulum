import 'package:flutter_test/flutter_test.dart';
import 'package:sfet_lehulum/core/phone.dart';

/// The Dart normalizePhone must map inputs EXACTLY like the backend
/// functions/src/validation.ts (kept in sync; see the TS test with the
/// same cases). Any mismatch would break phone-based login.
void main() {
  group('normalizePhone (mirror of functions/src/validation.ts)', () {
    test('maps Ethiopian local formats to 251xxxxxxxxx', () {
      expect(normalizePhone('0911234567'), '251911234567');
      expect(normalizePhone('911234567'), '251911234567');
      expect(normalizePhone('+251911234567'), '251911234567');
      expect(normalizePhone('251911234567'), '251911234567');
      expect(normalizePhone('00 251 91 123 4567'), '251911234567');
      expect(normalizePhone('(0911) 234-567'), '251911234567');
      expect(normalizePhone('0711234567'), '251711234567');
    });

    test('accepts other international numbers as 8-15 digits', () {
      expect(normalizePhone('+14155552671'), '14155552671');
      expect(normalizePhone('14155552671'), '14155552671');
      expect(normalizePhone('+971501234567'), '971501234567');
    });

    test('rejects malformed numbers', () {
      expect(normalizePhone(''), isNull);
      expect(normalizePhone('abc'), isNull);
      expect(normalizePhone('123'), isNull);
      expect(normalizePhone('091123456'), isNull);
      expect(normalizePhone('09112345678'), isNull);
      expect(normalizePhone('251811234567'), isNull);
      expect(normalizePhone('25191123456'), isNull);
      expect(normalizePhone('0'), isNull);
      expect(normalizePhone('09'), isNull);
    });

    test('auth email mapping', () {
      expect(phoneToAuthEmail('251911234567'),
          '251911234567@phone.sfetlehulum.app');
    });

    test('display formatting', () {
      expect(formatPhone('251911234567'), '+251 91 123 4567');
      expect(formatPhone('14155552671'), '14155552671');
    });
  });
}
