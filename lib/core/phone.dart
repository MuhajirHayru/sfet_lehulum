/// Phone normalization shared with the backend.
///
/// MUST stay in sync with `normalizePhone` in functions/src/validation.ts —
/// both sides must map the same user input to the same identity, otherwise
/// sign-up and login would disagree.
library;

/// Normalizes a phone number to digits-only international form without '+'.
///
/// Ethiopian formats accepted: 09xxxxxxxxx, 9xxxxxxxx, 2519xxxxxxxxx,
/// +2519xxxxxxxxx (and 00 251...). Other international numbers: 8-15 digits.
/// Returns null when the value is not usable.
String? normalizePhone(String raw) {
  var digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.startsWith('00')) digits = digits.substring(2);
  if (digits.startsWith('0')) {
    // Local form must be exactly 10 digits (09xxxxxxxxx / 07xxxxxxxxx).
    if (digits.length != 10) return null;
    digits = '251${digits.substring(1)}';
  } else if (digits.length == 9 && digits.startsWith('9')) {
    digits = '251$digits';
  }
  if (digits.startsWith('251')) {
    return RegExp(r'^251[79]\d{8}$').hasMatch(digits) ? digits : null;
  }
  return digits.length >= 8 && digits.length <= 15 ? digits : null;
}

/// The domain used for phone-mapped Auth identities.
///
/// Must equal AUTH_EMAIL_DOMAIN in functions/src/config.ts.
const String authEmailDomain = 'phone.sfetlehulum.app';

/// Maps a normalized phone number to the Firebase Auth identity used for
/// phone + password login. The Auth "email" is never shown to the user.
String phoneToAuthEmail(String normalizedPhone) =>
    '$normalizedPhone@$authEmailDomain';

/// Groups digits for display: 251 91 123 4567.
String formatPhone(String normalizedPhone) {
  if (normalizedPhone.length != 12 || !normalizedPhone.startsWith('251')) {
    return normalizedPhone;
  }
  final p = normalizedPhone.substring(3);
  return '+251 ${p.substring(0, 2)} ${p.substring(2, 5)} ${p.substring(5)}';
}
