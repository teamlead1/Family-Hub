/// Result of auto-detecting a single login identifier (Phone or Email).
class DetectedLoginInput {
  const DetectedLoginInput({
    required this.value,
    required this.isPhone,
  });

  final String value;
  final bool isPhone;
}

/// Normalizes and validates phone numbers (10-digit Indian mobile) and emails.
class AuthIdentifier {
  const AuthIdentifier._();

  static final RegExp _emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static String _extractTenDigits(String raw) {
    var digits = raw.replaceAll(RegExp(r'[\s\-\(\)\+]'), '');
    if (digits.startsWith('91') && digits.length > 10) {
      digits = digits.substring(2);
    } else if (digits.startsWith('0') && digits.length > 10) {
      digits = digits.substring(1);
    }
    return digits;
  }

  /// Strips formatting and leading `+91`/`91`/`0`, validates 10 digits,
  /// and returns `+91<10digits>`.
  static String normalizePhone(String input) {
    final digits = _extractTenDigits(input);
    if (digits.length != 10 || !RegExp(r'^\d{10}$').hasMatch(digits)) {
      throw ArgumentError('Enter a valid 10-digit mobile number.');
    }
    return '+91$digits';
  }

  /// Trims, lowercases, and validates an email address.
  static String normalizeEmail(String input) {
    final email = input.trim().toLowerCase();
    if (!_emailRegex.hasMatch(email)) {
      throw ArgumentError('Enter a valid email address.');
    }
    return email;
  }

  /// Auto-detects whether [input] is an email (contains `@`) or a 10-digit phone.
  static DetectedLoginInput detectLoginInput(String input) {
    final trimmed = input.trim();
    if (trimmed.contains('@')) {
      return DetectedLoginInput(
        value: normalizeEmail(trimmed),
        isPhone: false,
      );
    }
    return DetectedLoginInput(
      value: normalizePhone(trimmed),
      isPhone: true,
    );
  }

  static String? validatePhone(String? raw) {
    try {
      normalizePhone(raw ?? '');
      return null;
    } on ArgumentError catch (e) {
      return e.message?.toString() ?? 'Enter a valid 10-digit mobile number.';
    }
  }

  static String? validateEmail(String? raw) {
    try {
      normalizeEmail(raw ?? '');
      return null;
    } on ArgumentError catch (e) {
      return e.message?.toString() ?? 'Enter a valid email address.';
    }
  }

  static String? validateLoginInput(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) {
      return 'Enter your 10-digit mobile number or email';
    }
    try {
      detectLoginInput(trimmed);
      return null;
    } on ArgumentError catch (e) {
      return e.message?.toString() ??
          'Enter a valid 10-digit mobile number or email.';
    }
  }
}
