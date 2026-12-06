import 'package:flutter/material.dart';
import '../services/translations.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Reusable input validators with user-friendly error prompts.
class InputValidators {
  /// Ensures field is not empty or whitespace only.
  static String? required(String? value, {String fieldName = 'This field'}) {
    if (value == null || value.trim().isEmpty) {
      return tr('{0} is required. Please try again.', [fieldName]);
    }
    return null;
  }

  /// Validates letters and spaces only (alphabetic).
  static String? lettersOnly(String? value, {String fieldName = 'This field'}) {
    final req = required(value, fieldName: fieldName);
    if (req != null) return req;

    final trimmed = value!.trim();
    // Letters in any language (ñ, é ...), spaces, and . ' - for names like
    // "Ma. Cristina Peña" or "Dela Cruz-Santos".
    final regex = RegExp(r"^[\p{L}\s.'-]+$", unicode: true);
    if (!regex.hasMatch(trimmed)) {
      return tr('{0} can only contain letters, spaces and . \' -. Please try again.', [fieldName]);
    }
    return null;
  }

  /// Short labels such as "Lola's house" or "Store #2".
  static String? label(String? value, {String fieldName = 'This field', int max = 40}) {
    final req = required(value, fieldName: fieldName);
    if (req != null) return req;
    final trimmed = value!.trim();
    if (trimmed.length > max) return tr('{0} cannot exceed {1} characters.', [fieldName, max]);
    final regex = RegExp(r"^[\p{L}\p{N}\s.,'#()/&-]+$", unicode: true);
    if (!regex.hasMatch(trimmed)) {
      return tr('{0} contains characters that are not allowed.', [fieldName]);
    }
    return null;
  }

  /// Validates numbers only (digits).
  static String? numbersOnly(String? value, {String fieldName = 'This field'}) {
    final req = required(value, fieldName: fieldName);
    if (req != null) return req;

    final trimmed = value!.trim();
    final regex = RegExp(r'^[0-9]+$');
    if (!regex.hasMatch(trimmed)) {
      return tr('{0} must contain numbers only. Please try again.', [fieldName]);
    }
    return null;
  }

  /// Validates letters and numbers only (alphanumeric), with optional spaces.
  static String? alphanumeric(
    String? value, {
    String fieldName = 'This field',
    bool allowSpaces = true,
  }) {
    final req = required(value, fieldName: fieldName);
    if (req != null) return req;

    final trimmed = value!.trim();
    final pattern = allowSpaces ? r'^[a-zA-Z0-9\s]+$' : r'^[a-zA-Z0-9]+$';
    final regex = RegExp(pattern);
    if (!regex.hasMatch(trimmed)) {
      return tr('{0} must contain letters and numbers only. Please try again.', [fieldName]);
    }
    return null;
  }

  /// Validates numeric / decimal values.
  static String? decimalNumber(
    String? value, {
    String fieldName = 'This field',
    double? min,
    double? max,
  }) {
    final req = required(value, fieldName: fieldName);
    if (req != null) return req;

    final trimmed = value!.trim();
    final parsed = double.tryParse(trimmed);
    if (parsed == null) {
      return tr('Please enter a valid number for {0}. Please try again.', [fieldName]);
    }

    if (min != null && parsed < min) {
      return tr('{0} must be at least {1}. Please try again.', [fieldName, min]);
    }

    if (max != null && parsed > max) {
      return tr('{0} cannot exceed {1}. Please try again.', [fieldName, max]);
    }

    return null;
  }

  /// Validates standard email address format.
  static String? email(String? value) {
    final req = required(value, fieldName: tr('Email address'));
    if (req != null) return req;

    final trimmed = value!.trim();
    final regex = RegExp(r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$');
    if (!regex.hasMatch(trimmed)) {
      return tr('Please enter a valid email address (e.g. user@example.com). Please try again.');
    }
    return null;
  }

  /// Philippine mobile number: 09XXXXXXXXX or +639XXXXXXXXX.
  static String? phone(String? value) {
    final req = required(value, fieldName: tr('Phone number'));
    if (req != null) return req;

    final trimmed = value!.trim().replaceAll(RegExp(r'[\s-]'), '');
    final regex = RegExp(r'^(09\d{9}|\+639\d{9})$');
    if (!regex.hasMatch(trimmed)) {
      return tr('Enter a mobile number like 09171234567.');
    }
    return null;
  }

  /// Same as [phone] but an empty value is allowed.
  static String? optionalPhone(String? value) =>
      (value == null || value.trim().isEmpty) ? null : phone(value);

  /// Validates minimum character length.
  static String? minLength(
    String? value,
    int min, {
    String fieldName = 'This field',
  }) {
    if (value == null || value.trim().length < min) {
      return tr('{0} must be at least {1} characters long. Please try again.', [fieldName, min]);
    }
    return null;
  }

  /// Validates maximum character length.
  static String? maxLength(
    String? value,
    int max, {
    String fieldName = 'This field',
  }) {
    if (value != null && value.trim().length > max) {
      return tr('{0} cannot exceed {1} characters. Please try again.', [fieldName, max]);
    }
    return null;
  }

  /// Validates password strength (min 8 chars, 1 uppercase, 1 lowercase, 1 number, 1 special char).
  static String? password(String? value) {
    final req = required(value, fieldName: tr('Password'));
    if (req != null) return req;

    if (value!.length < 8) {
      return tr('Password must be at least 8 characters long. Please try again.');
    }
    if (!value.contains(RegExp(r'[A-Z]'))) {
      return tr('Password must contain at least one uppercase letter (A-Z). Please try again.');
    }
    if (!value.contains(RegExp(r'[a-z]'))) {
      return tr('Password must contain at least one lowercase letter (a-z). Please try again.');
    }
    if (!value.contains(RegExp(r'[0-9]'))) {
      return tr('Password must contain at least one number (0-9). Please try again.');
    }
    if (!value.contains(RegExp(r'[!@#$%^&*(),.?":{}|<>]'))) {
      return tr('Password must contain at least one special character (!@#\$%). Please try again.');
    }
    return null;
  }

  /// Combines multiple validator functions in sequence.
  static String? Function(String?) combine(
    List<String? Function(String?)> validators,
  ) {
    return (String? value) {
      for (final validator in validators) {
        final error = validator(value);
        if (error != null) return error;
      }
      return null;
    };
  }
}

/// Helper input formatters to enforce letter-only, number-only, or alphanumeric typing.
class InputFormatters {
  /// Denies non-letter characters (allows letters A-Z, a-z and spaces).
  static TextInputFormatter get lettersOnly =>
      FilteringTextInputFormatter.allow(RegExp(r"[\p{L}\s.'-]", unicode: true));

  /// Denies non-digit characters (allows digits 0-9).
  static TextInputFormatter get numbersOnly =>
      FilteringTextInputFormatter.digitsOnly;

  /// Denies non-alphanumeric characters (allows letters, numbers, spaces).
  static TextInputFormatter get alphanumeric =>
      FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9\s]'));

  /// Allows decimal numbers (digits and single decimal point).
  static TextInputFormatter get decimal =>
      FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'));
}

/// General App & Form Error Handler for showing alerts and retry prompts.
class InputErrorHandler {
  /// Displays a SnackBar with an error message and a retry action.
  static void showErrorSnackBar(
    BuildContext context,
    String message, {
    VoidCallback? onRetry,
  }) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: Colors.red.shade700,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        content: Text(
          message,
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
        ),
        action: onRetry != null
            ? SnackBarAction(
                label: tr('TRY AGAIN'),
                textColor: Colors.yellowAccent,
                onPressed: onRetry,
              )
            : SnackBarAction(
                label: 'OK',
                textColor: Colors.white,
                onPressed: () {},
              ),
      ),
    );
  }

  /// Displays a retry alert dialog when user input or operations fail.
  static Future<void> showRetryDialog(
    BuildContext context, {
    String title = 'Input Error',
    required String message,
    VoidCallback? onRetry,
  }) async {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red, size: 28),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
            ),
          ],
        ),
        content: Text(
          message,
          style: TextStyle(fontSize: 14, color: Color(0xFF334155)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr('Cancel'), style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Color(0xFF0284C7),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () {
              Navigator.pop(dialogContext);
              if (onRetry != null) onRetry();
            },
            child: Text(tr('Try Again'), style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  /// Transforms raw exceptions into readable error prompt strings.
  static String parseError(dynamic error) {
    if (error == null) return tr('An error occurred. Please try again.');
    final str = error.toString();
    if (str.contains('network') || str.contains('SocketException')) {
      return tr('Network error detected. Please check your connection and try again.');
    }
    if (str.contains('Invalid input')) {
      return tr('Invalid input format. Please try again.');
    }
    if (error is PostgrestException) {
      if (error.code == '42501' || error.message.contains('row-level security')) {
        return tr('You are not allowed to do that.');
      }
      // Messages raised by our own SQL functions are written for users.
      return error.message;
    }
    if (error is AuthException) return error.message;
    if (str.contains('row-level security')) {
      return tr('You are not allowed to do that.');
    }
    return str.replaceAll('Exception: ', '');
  }
}

/// Short form used by screens: a message that is safe to show to users.
String friendlyError(Object? error) => InputErrorHandler.parseError(error);
