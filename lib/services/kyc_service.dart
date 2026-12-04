import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';

class OtpActionResult {
  final bool ok;
  final String message;
  final String? token;
  final int? waitSeconds;

  const OtpActionResult({
    required this.ok,
    required this.message,
    this.token,
    this.waitSeconds,
  });
}

class KycService {
  KycService._();

  static final SupabaseClient _client = Supabase.instance.client;

  static Map<String, dynamic>? _parseBody(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.trim().startsWith('{')) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static Future<OtpActionResult> sendEmailOtp(
      String email, {
        required String purpose, // 'signup' | 'reset'
      }) async {
    try {
      final res = await _client.functions.invoke(
        'send-email-otp',
        body: {
          'email': email.trim().toLowerCase(),
          'purpose': purpose,
        },
      );
      final map = _parseBody(res.data);
      final waitSecs = (map?['wait_seconds'] is int)
          ? map!['wait_seconds'] as int
          : int.tryParse(map?['wait_seconds']?.toString() ?? '');

      if (res.status < 200 || res.status >= 300 || map?['error'] != null) {
        return OtpActionResult(
          ok: false,
          message: map?['error']?.toString() ?? 'Unable to send OTP code.',
          waitSeconds: waitSecs,
        );
      }

      return OtpActionResult(
        ok: true,
        message: map?['message']?.toString() ?? 'OTP sent if account is eligible.',
        waitSeconds: waitSecs,
      );
    } on FunctionException catch (e) {
      final map = _parseBody(e.details);
      final waitSecs = int.tryParse(map?['wait_seconds']?.toString() ?? '');
      return OtpActionResult(
        ok: false,
        message: map?['error']?.toString() ?? 'Unable to send OTP code.',
        waitSeconds: waitSecs,
      );
    } catch (_) {
      return const OtpActionResult(
        ok: false,
        message: 'Network error while sending OTP code.',
      );
    }
  }

  static Future<OtpActionResult> verifyEmailOtp(
      String email,
      String code, {
        required String purpose, // 'signup' | 'reset'
      }) async {
    try {
      final res = await _client.functions.invoke(
        'verify-email-otp',
        body: {
          'email': email.trim().toLowerCase(),
          'code': code.trim(),
          'purpose': purpose,
        },
      );
      final map = _parseBody(res.data);

      if (res.status < 200 || res.status >= 300 || map?['error'] != null) {
        return OtpActionResult(
          ok: false,
          message: map?['error']?.toString() ?? 'Invalid or expired OTP code.',
        );
      }

      final token = map?['token']?.toString();
      return OtpActionResult(
        ok: token != null && token.isNotEmpty,
        message: map?['message']?.toString() ?? 'OTP verified.',
        token: token,
      );
    } on FunctionException catch (e) {
      final map = _parseBody(e.details);
      return OtpActionResult(
        ok: false,
        message: map?['error']?.toString() ?? 'Invalid or expired OTP code.',
      );
    } catch (_) {
      return const OtpActionResult(
        ok: false,
        message: 'Network error while verifying OTP code.',
      );
    }
  }

  static Future<void> submitPendingIfAny() async {
    // Keep any queued/pending KYC submission logic here if needed.
  }
}