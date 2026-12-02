import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../../services/kyc_service.dart';
import '../../utils/validators.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  static const _primary = Color(0xFF0284C7);

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  int _step = 0; // 0 = account info, 1 = email verification code

  // Email verification
  final _codeController = TextEditingController();
  int _cooldown = 0;
  Timer? _cooldownTimer;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _passwordController.addListener(_onPasswordChanged);
  }

  void _onPasswordChanged() => setState(() {});

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _codeController.dispose();
    _passwordController.removeListener(_onPasswordChanged);
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  // Password Strength Helpers
  bool get _hasMinLength => _passwordController.text.length >= 8;
  bool get _hasUppercase => _passwordController.text.contains(RegExp(r'[A-Z]'));
  bool get _hasLowercase => _passwordController.text.contains(RegExp(r'[a-z]'));
  bool get _hasNumber => _passwordController.text.contains(RegExp(r'[0-9]'));
  bool get _hasSpecialChar =>
      _passwordController.text.contains(RegExp(r'[!@#$%^&*(),.?":{}|<>]'));

  bool get _isPasswordStrong =>
      _hasMinLength && _hasUppercase && _hasLowercase && _hasNumber && _hasSpecialChar;

  // Step 0 -> Step 1: Request Email OTP Code
  Future<void> _nextFromAccount() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_isPasswordStrong) {
      setState(() => _errorMessage =
          'Please meet all strong password requirements before continuing.');
      return;
    }

    final email = _emailController.text.trim().toLowerCase();

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final result = await KycService.sendEmailOtp(email);
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (!result.ok) {
      setState(() => _errorMessage = result.message);
      if (result.waitSeconds != null) _startCooldown(result.waitSeconds!);
      return;
    }

    _codeController.clear();
    _startCooldown(60);
    setState(() => _step = 1);
  }

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    setState(() => _cooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() => _cooldown = _cooldown - 1);
      if (_cooldown <= 0) timer.cancel();
    });
  }

  Future<void> _resendCode() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    final result = await KycService.sendEmailOtp(_emailController.text.trim().toLowerCase());
    if (!mounted) return;
    setState(() => _isLoading = false);
    if (!result.ok) {
      setState(() => _errorMessage = result.message);
      if (result.waitSeconds != null) _startCooldown(result.waitSeconds!);
      return;
    }
    _codeController.clear();
    _startCooldown(60);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('A new code was sent to your email.')),
    );
  }

  // Step 1: Verify Email OTP and Create Customer Account
  Future<void> _verifyCodeAndRegister() async {
    final code = _codeController.text.trim();
    if (code.length != 6) {
      setState(() => _errorMessage = 'Enter the 6-digit code from your email.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final email = _emailController.text.trim().toLowerCase();
    final fullName = _nameController.text.trim();
    final password = _passwordController.text;

    final result = await KycService.verifyEmailOtp(email, code);
    if (!mounted) return;

    if (!result.ok) {
      setState(() {
        _isLoading = false;
        _errorMessage = result.message;
      });
      return;
    }

    // OTP Verified! Create user account directly in Supabase
    try {
      await Supabase.instance.client.auth.signUp(
        email: email,
        password: password,
        data: {
          'full_name': fullName,
          'role': 'customer',
        },
      );

      if (!mounted) return;
      setState(() => _isLoading = false);

      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Column(
            children: [
              Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 64),
              SizedBox(height: 12),
              Text(
                'Account Created!',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
              ),
            ],
          ),
          content: const Text(
            'Your Wacky Water customer account has been created successfully. You can log in now.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: Color(0xFF475569)),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _primary,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  if (mounted) Navigator.pop(context); // Return to login
                },
                child: const Text(
                  'Continue to Login',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      );
    } on AuthException catch (e) {
      setState(() {
        _isLoading = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not create account: $e';
      });
    }
  }

  void _back() {
    if (_step == 0) {
      Navigator.pop(context);
    } else {
      setState(() {
        _errorMessage = null;
        _step = 0;
      });
    }
  }

  InputDecoration _fieldDecoration(String label, IconData icon, {Widget? suffix}) {
    return InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
      prefixIcon: Icon(icon),
      filled: true,
      fillColor: Colors.white,
      suffixIcon: suffix,
    );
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
    const labels = ['Account Info', 'Email Verification'];
    return Row(
      children: List.generate(2, (i) {
        final active = i <= _step;
        return Expanded(
          child: Column(
            children: [
              Container(
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: active ? _primary : const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                labels[i],
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                  color: active ? _primary : const Color(0xFF94A3B8),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _primaryButton(String label, VoidCallback? onPressed) {
    return SizedBox(
      height: 52,
      child: ElevatedButton(
        style: ElevatedButton.styleFrom(
          backgroundColor: _primary,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: _isLoading ? null : onPressed,
        child: _isLoading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            : Text(label,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
      ),
    );
  }

  Widget _accountStep() {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            inputFormatters: [InputFormatters.lettersOnly],
            decoration: _fieldDecoration('Full Name', Icons.person_outline),
            validator: (v) => InputValidators.lettersOnly(v, fieldName: 'Full name'),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            decoration: _fieldDecoration('Email Address', Icons.email_outlined),
            validator: (v) => InputValidators.email(v),
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: _fieldDecoration(
              'Password',
              Icons.lock_outline,
              suffix: IconButton(
                icon: Icon(_obscurePassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined),
                onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
              ),
            ),
            validator: (v) => InputValidators.password(v),
          ),
          if (_passwordController.text.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Password Requirements:',
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF334155)),
                  ),
                  const SizedBox(height: 4),
                  _buildRequirementChip('At least 8 characters long', _hasMinLength),
                  _buildRequirementChip('Contains uppercase letter (A-Z)', _hasUppercase),
                  _buildRequirementChip('Contains lowercase letter (a-z)', _hasLowercase),
                  _buildRequirementChip('Contains a number (0-9)', _hasNumber),
                  _buildRequirementChip('Contains a special character (!@#\$%)', _hasSpecialChar),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextFormField(
            controller: _confirmController,
            obscureText: _obscureConfirmPassword,
            decoration: _fieldDecoration(
              'Confirm Password',
              Icons.lock_outline,
              suffix: IconButton(
                icon: Icon(_obscureConfirmPassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined),
                onPressed: () =>
                    setState(() => _obscureConfirmPassword = !_obscureConfirmPassword),
              ),
            ),
            validator: (v) =>
                v != _passwordController.text ? 'Passwords do not match. Please try again.' : null,
          ),
          if (_errorMessage != null) _errorText(),
          const SizedBox(height: 24),
          _primaryButton('Next: Verify Email', _nextFromAccount),
        ],
      ),
    );
  }

  Widget _emailStep() {
    final email = _emailController.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Icon(Icons.mark_email_read_outlined, size: 56, color: _primary),
        const SizedBox(height: 14),
        Text(
          'We sent a 6-digit code to\n$email\nEnter it below to verify and complete your registration.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: Color(0xFF475569), fontSize: 13.5, height: 1.4),
        ),
        const SizedBox(height: 22),
        TextField(
          controller: _codeController,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          maxLength: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 12),
          decoration: const InputDecoration(
            counterText: '',
            hintText: '------',
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
          ),
          onSubmitted: (_) => _verifyCodeAndRegister(),
        ),
        if (_errorMessage != null) _errorText(),
        const SizedBox(height: 20),
        _primaryButton('VERIFY CODE & CREATE ACCOUNT', _verifyCodeAndRegister),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: (_cooldown > 0 || _isLoading) ? null : _resendCode,
            child: Text(_cooldown > 0 ? 'Resend code in ${_cooldown}s' : 'Resend code'),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: _isLoading ? null : () => setState(() { _step = 0; _errorMessage = null; }),
            child: const Text('Use a different email'),
          ),
        ),
        const Text(
          'Check your spam folder if you do not see the email. The code expires in 10 minutes.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11.5, color: Color(0xFF94A3B8)),
        ),
      ],
    );
  }

  Widget _errorText() {
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Text(
        _errorMessage!,
        style: const TextStyle(color: Colors.red, fontSize: 13, fontWeight: FontWeight.w500),
        textAlign: TextAlign.center,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titles = ['Create Account', 'Verify Your Email'];
    final subtitles = [
      'Enter your details to order water refills',
      'Step 2 of 2: Enter the 6-digit OTP code sent to your email',
    ];

    return WaterRippleScaffold(
      appBar: AppBar(
        title: const Text('Create Account'),
        leading: BackButton(onPressed: _isLoading ? null : _back),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _stepIndicator(),
                const SizedBox(height: 20),
                const Icon(Icons.water_drop_rounded, size: 56, color: _primary),
                const SizedBox(height: 12),
                Text(
                  titles[_step],
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF0F172A),
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitles[_step],
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: const Color(0xFF64748B)),
                ),
                const SizedBox(height: 24),
                if (_step == 0) _accountStep(),
                if (_step == 1) _emailStep(),
                const SizedBox(height: 14),
                if (_step == 0)
                  TextButton(
                    onPressed: _isLoading ? null : () => Navigator.pop(context),
                    child: const Text('Already have an account? Log in'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
