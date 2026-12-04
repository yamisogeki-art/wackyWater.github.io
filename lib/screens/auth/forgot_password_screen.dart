import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/kyc_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/validators.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../../widgets/brand_header.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _emailFormKey = GlobalKey<FormState>();
  final _passwordFormKey = GlobalKey<FormState>();

  final _emailController = TextEditingController();
  final _otpController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  int _step = 0; // 0 = enter email, 1 = enter OTP, 2 = set new password
  bool _isLoading = false;
  bool _obscureNewPassword = true;
  bool _obscureConfirmPassword = true;
  String? _errorMessage;
  String? _emailToken;
  int _cooldown = 0;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _newPasswordController.addListener(_onPasswordChanged);
  }

  void _onPasswordChanged() => setState(() {});

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _newPasswordController.removeListener(_onPasswordChanged);
    _emailController.dispose();
    _otpController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  bool get _hasMinLength => _newPasswordController.text.length >= 8;
  bool get _hasUppercase => _newPasswordController.text.contains(RegExp(r'[A-Z]'));
  bool get _hasLowercase => _newPasswordController.text.contains(RegExp(r'[a-z]'));
  bool get _hasNumber => _newPasswordController.text.contains(RegExp(r'[0-9]'));
  bool get _hasSpecialChar =>
      _newPasswordController.text.contains(RegExp(r'[!@#$%^&*(),.?":{}|<>]'));

  bool get _isPasswordStrong =>
      _hasMinLength &&
          _hasUppercase &&
          _hasLowercase &&
          _hasNumber &&
          _hasSpecialChar;

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    setState(() => _cooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldown <= 1) {
        setState(() => _cooldown = 0);
        timer.cancel();
      } else {
        setState(() => _cooldown = _cooldown - 1);
      }
    });
  }

  String _extractFunctionError(dynamic details, String fallback) {
    dynamic parsed = details;
    if (parsed is String && parsed.trim().startsWith('{')) {
      try {
        parsed = jsonDecode(parsed);
      } catch (_) {}
    }
    if (parsed is Map && parsed['error'] != null) {
      return parsed['error'].toString();
    }
    if (parsed is String &&
        parsed.trim().isNotEmpty &&
        !parsed.trim().startsWith('{')) {
      return parsed.trim();
    }
    return fallback;
  }

  Future<void> _sendOtp() async {
    if (_step == 0 && !(_emailFormKey.currentState?.validate() ?? false)) return;

    final email = _emailController.text.trim().toLowerCase();
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await KycService.sendEmailOtp(email, purpose: 'reset');
      if (!mounted) return;
      setState(() => _isLoading = false);

      if (!result.ok) {
        setState(() => _errorMessage = result.message);
        if (result.waitSeconds != null) _startCooldown(result.waitSeconds!);
        return;
      }

      _otpController.clear();
      _startCooldown(result.waitSeconds ?? 60);
      setState(() => _step = 1);
    } catch (e) {
      debugPrint('sendOtp failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to send the code. Please try again.';
      });
    }
  }

  Future<void> _verifyOtp() async {
    final code = _otpController.text.trim();
    if (code.length != 6) {
      setState(() => _errorMessage = 'Enter the 6-digit code from your email.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final email = _emailController.text.trim().toLowerCase();
      final result = await KycService.verifyEmailOtp(
        email,
        code,
        purpose: 'reset',
      );
      if (!mounted) return;
      setState(() => _isLoading = false);

      if (!result.ok || result.token == null || result.token!.isEmpty) {
        setState(() => _errorMessage =
        result.message.isNotEmpty ? result.message : 'Unable to verify email.');
        return;
      }

      _cooldownTimer?.cancel();
      setState(() {
        _cooldown = 0;
        _emailToken = result.token;
        _errorMessage = null;
        _step = 2;
      });
    } catch (e) {
      debugPrint('verifyOtp failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to verify email. Please try again.';
      });
    }
  }

  Future<void> _updatePassword() async {
    if (!(_passwordFormKey.currentState?.validate() ?? false)) return;

    if (!_isPasswordStrong) {
      setState(() => _errorMessage = 'Please meet all strong password requirements.');
      return;
    }

    if (_emailToken == null || _emailToken!.isEmpty) {
      setState(() {
        _errorMessage = 'Verification expired. Please verify your email OTP again.';
        _step = 1;
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final email = _emailController.text.trim().toLowerCase();
      final newPassword = _newPasswordController.text;

      final res = await Supabase.instance.client.functions.invoke(
        'reset-password',
        body: {
          'email': email,
          'token': _emailToken,
          'new_password': newPassword,
        },
      );

      final dataMap = res.data is Map
          ? res.data as Map
          : (res.data is String && res.data.toString().trim().startsWith('{')
          ? jsonDecode(res.data as String) as Map
          : null);

      if (res.status < 200 ||
          res.status >= 300 ||
          (dataMap != null && dataMap['error'] != null)) {
        final err = dataMap != null && dataMap['error'] != null
            ? dataMap['error'].toString()
            : 'Failed to reset password (HTTP ${res.status})';
        throw Exception(err);
      }

      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _emailToken = null;
      });

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Column(
            children: [
              Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 60),
              SizedBox(height: 12),
              Text(
                'Password Updated!',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
              ),
            ],
          ),
          content: const Text(
            'Your password has been changed successfully. You can now log in with your new password.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Color(0xFF475569)),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  if (mounted) Navigator.pop(context);
                },
                child: const Text(
                  'Return to Login',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      );
    } on FunctionException catch (e) {
      debugPrint('reset-password failed: ${e.status} ${e.details}');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = _extractFunctionError(
          e.details,
          'Could not update password. Please try again.',
        );
      });
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      debugPrint('updatePassword failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not update password. Please try again.';
      });
    }
  }

  Widget _buildRequirementChip(String label, bool isMet) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        children: [
          Icon(
            isMet ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 16,
            color: isMet ? const Color(0xFF10B981) : const Color(0xFF94A3B8),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: isMet ? const Color(0xFF15803D) : const Color(0xFF64748B),
              fontWeight: isMet ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepIndicator() {
    const labels = ['Email', 'Verify OTP', 'New Password'];
    return Row(
      children: List.generate(3, (i) {
        final active = i <= _step;
        return Expanded(
          child: Column(
            children: [
              Container(
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: active ? AppColors.primary : const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                labels[i],
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                  color: active ? AppColors.primary : const Color(0xFF94A3B8),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _loadingOr(String label) {
    return _isLoading
        ? const SizedBox(
      width: 20,
      height: 20,
      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
    )
        : Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold));
  }

  ButtonStyle get _buttonStyle => ElevatedButton.styleFrom(
    backgroundColor: AppColors.primary,
    foregroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(title: const Text('Forgot Password')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 20, 28, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _stepIndicator(),
                const SizedBox(height: 24),
                const BrandHeader(),
                const SizedBox(height: 24),
                if (_step == 0)
                  Form(
                    key: _emailFormKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Enter Registered Email',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textDark,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          "If this email is registered, we'll send a 6-digit OTP code.",
                          style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                        ),
                        const SizedBox(height: 20),
                        TextFormField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          decoration: InputDecoration(
                            labelText: 'Email address',
                            prefixIcon: const Icon(Icons.email_outlined),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          validator: (v) => InputValidators.email(v),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          height: 52,
                          child: ElevatedButton(
                            style: _buttonStyle,
                            onPressed: _isLoading ? null : _sendOtp,
                            child: _loadingOr('SEND OTP CODE'),
                          ),
                        ),
                      ],
                    ),
                  )
                else if (_step == 1) ...[
                  const Icon(
                    Icons.mark_email_read_outlined,
                    size: 56,
                    color: AppColors.primary,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'If ${_emailController.text.trim()} is registered, we sent a 6-digit OTP code.\nEnter it below to verify your request.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF475569),
                      fontSize: 13.5,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _otpController,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: 6,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    style: const TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 12,
                    ),
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '------',
                      filled: true,
                      fillColor: Color(0xFFF8FAFC),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                      ),
                    ),
                    onSubmitted: (_) => _verifyOtp(),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      style: _buttonStyle,
                      onPressed: _isLoading ? null : _verifyOtp,
                      child: _loadingOr('VERIFY OTP CODE'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton(
                        onPressed: (_cooldown > 0 || _isLoading) ? null : _sendOtp,
                        child: Text(
                          _cooldown > 0 ? 'Resend in ${_cooldown}s' : 'Resend OTP',
                        ),
                      ),
                      const Text('•', style: TextStyle(color: Color(0xFF94A3B8))),
                      TextButton(
                        onPressed: _isLoading
                            ? null
                            : () {
                          _cooldownTimer?.cancel();
                          setState(() {
                            _cooldown = 0;
                            _errorMessage = null;
                            _step = 0;
                          });
                        },
                        child: const Text('Change Email'),
                      ),
                    ],
                  ),
                ] else if (_step == 2)
                  Form(
                    key: _passwordFormKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Set New Password',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textDark,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'OTP verified! Enter and confirm your new password.',
                          style: TextStyle(color: AppColors.textMuted, fontSize: 13),
                        ),
                        const SizedBox(height: 20),
                        TextFormField(
                          controller: _newPasswordController,
                          obscureText: _obscureNewPassword,
                          decoration: InputDecoration(
                            labelText: 'New Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureNewPassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                              onPressed: () => setState(
                                    () => _obscureNewPassword = !_obscureNewPassword,
                              ),
                            ),
                          ),
                          validator: (v) => InputValidators.password(v),
                        ),
                        if (_newPasswordController.text.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Password Requirements:',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                _buildRequirementChip(
                                  'At least 8 characters long',
                                  _hasMinLength,
                                ),
                                _buildRequirementChip(
                                  'Contains uppercase letter (A-Z)',
                                  _hasUppercase,
                                ),
                                _buildRequirementChip(
                                  'Contains lowercase letter (a-z)',
                                  _hasLowercase,
                                ),
                                _buildRequirementChip(
                                  'Contains a number (0-9)',
                                  _hasNumber,
                                ),
                                _buildRequirementChip(
                                  'Contains a special character (!@#\$%)',
                                  _hasSpecialChar,
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        TextFormField(
                          controller: _confirmPasswordController,
                          obscureText: _obscureConfirmPassword,
                          decoration: InputDecoration(
                            labelText: 'Confirm New Password',
                            prefixIcon: const Icon(Icons.lock_outline),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureConfirmPassword
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                              onPressed: () => setState(
                                    () => _obscureConfirmPassword =
                                !_obscureConfirmPassword,
                              ),
                            ),
                          ),
                          validator: (v) {
                            if (v != _newPasswordController.text) {
                              return 'Passwords do not match.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          height: 52,
                          child: ElevatedButton(
                            style: _buttonStyle,
                            onPressed: _isLoading ? null : _updatePassword,
                            child: _loadingOr('UPDATE PASSWORD'),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    _errorMessage!,
                    style: const TextStyle(
                      color: Colors.red,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: 20),
                Center(
                  child: TextButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    child: const Text(
                      'Back to Login',
                      style: TextStyle(
                        color: AppColors.primary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}