enum AuthLoginMethod { phone, email }

/// Normalized login identifier for Supabase Auth.
class NormalizedAuthIdentifier {
  const NormalizedAuthIdentifier({
    required this.method,
    required this.supabaseEmail,
    this.phoneDisplay,
    this.phoneE164,
  });

  final AuthLoginMethod method;
  final String supabaseEmail;
  final String? phoneDisplay;
  final String? phoneE164;
}

/// Normalizes and validates phone numbers (10-digit Indian mobile) and emails.
class AuthIdentifier {
  const AuthIdentifier._();

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  /// Strips spaces, dashes, parentheses, and leading `+91`, `91`, or `0`.
  static String extractTenDigits(String raw) {
    var digits = raw.replaceAll(RegExp(r'[\s\-\(\)\+]'), '');
    if (digits.startsWith('91') && digits.length > 10) {
      digits = digits.substring(2);
    } else if (digits.startsWith('0') && digits.length > 10) {
      digits = digits.substring(1);
    }
    return digits;
  }

  static String? validatePhone(String? raw) {
    final digits = extractTenDigits(raw ?? '');
    if (digits.length != 10 || !RegExp(r'^\d{10}$').hasMatch(digits)) {
      return 'Enter a valid 10-digit mobile number';
    }
    return null;
  }

  static String? validateEmail(String? raw) {
    final trimmed = (raw ?? '').trim().toLowerCase();
    if (!_emailRegex.hasMatch(trimmed)) {
      return 'Enter a valid email address';
    }
    return null;
  }

  static NormalizedAuthIdentifier normalize({
    required AuthLoginMethod method,
    required String input,
  }) {
    if (method == AuthLoginMethod.phone) {
      final digits = extractTenDigits(input);
      if (digits.length != 10 || !RegExp(r'^\d{10}$').hasMatch(digits)) {
        throw ArgumentError('Enter a valid 10-digit mobile number.');
      }
      return NormalizedAuthIdentifier(
        method: AuthLoginMethod.phone,
        supabaseEmail: '91$digits@familyhub.local',
        phoneDisplay: '+91 $digits',
        phoneE164: '+91$digits',
      );
    }

    final email = input.trim().toLowerCase();
    if (!_emailRegex.hasMatch(email)) {
      throw ArgumentError('Enter a valid email address.');
    }
    return NormalizedAuthIdentifier(
      method: AuthLoginMethod.email,
      supabaseEmail: email,
    );
  }
}
