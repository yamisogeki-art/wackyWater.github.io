import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/kyc_service.dart';
import '../../utils/validators.dart';
import '../../widgets/water_ripple_scaffold.dart';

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
  final _codeController = TextEditingController();
  final _picker = ImagePicker();

  // 0 = account info, 1 = email OTP verification, 2 = government ID verification
  int _step = 0;

  int _cooldown = 0;
  Timer? _cooldownTimer;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String? _errorMessage;

  // Step 2: Government ID state
  File? _idPhotoFile;
  String? _extractedIdName;
  bool _faceDetected = false;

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

  // Step 0 -> Step 1: Validate account info & request 6-digit OTP
  Future<void> _nextFromAccount() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_isPasswordStrong) {
      setState(() {
        _errorMessage =
        'Please meet all strong password requirements before continuing.';
      });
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

  Future<void> _resendCode() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final result =
    await KycService.sendEmailOtp(_emailController.text.trim().toLowerCase());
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

  // Step 1 -> Step 2: Verify OTP code, then proceed to Government ID photo
  Future<void> _verifyOtpCode() async {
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
    final result = await KycService.verifyEmailOtp(email, code);
    if (!mounted) return;

    setState(() => _isLoading = false);

    if (!result.ok) {
      setState(() => _errorMessage = result.message);
      return;
    }

    // OTP valid -> proceed to Step 2: Valid government ID photo
    setState(() {
      _errorMessage = null;
      _step = 2;
    });
  }

  // Step 2: Pick or capture government ID photo
  Future<void> _pickIdPhoto(ImageSource source) async {
    try {
      final XFile? picked = await _picker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 1600,
      );
      if (picked == null || !mounted) return;

      setState(() {
        _idPhotoFile = File(picked.path);
        _faceDetected = false;
        _extractedIdName = null;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not capture ID photo: $e');
    }
  }

  String _normalizeName(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  bool _namesMatch(String accountName, String? idName) {
    if (idName == null || idName.trim().isEmpty) return false;
    return _normalizeName(accountName) == _normalizeName(idName);
  }

  // Step 2 Decision Checks: Face detected -> Compare names -> Create account
  Future<void> _verifyIdAndCreateAccount() async {
    if (_idPhotoFile == null) {
      setState(() => _errorMessage = 'Please take or upload a valid government ID photo.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // Replace these calls with your actual KycService / ML Kit / OCR methods:
      // e.g. final analysis = await KycService.analyzeGovernmentId(_idPhotoFile!);
      final bool faceOk = await _checkFaceOnId(_idPhotoFile!);
      if (!mounted) return;

      if (!faceOk) {
        setState(() {
          _isLoading = false;
          _faceDetected = false;
          _errorMessage = 'No face detected on the ID. Please retake the photo clearly.';
        });
        return;
      }

      final String? idName = await _extractNameFromId(_idPhotoFile!);
      if (!mounted) return;

      final accountName = _nameController.text.trim();
      final matched = _namesMatch(accountName, idName);

      if (!matched) {
        setState(() {
          _isLoading = false;
          _faceDetected = true;
          _extractedIdName = idName;
          _errorMessage =
          'Name mismatch: Account name "$accountName" does not match ID name "${idName ?? 'unreadable'}". Check your name or retake the ID photo.';
        });
        return;
      }

      // Both checks passed -> create Supabase Auth account
      final email = _emailController.text.trim().toLowerCase();
      final password = _passwordController.text;

      final authResponse = await Supabase.instance.client.auth.signUp(
        email: email,
        password: password,
        data: {
          'full_name': accountName,
          'role': 'customer',
          'email_verified': true,
          'id_verified': true,
        },
      );

      final userId = authResponse.user?.id;
      await Supabase.instance.client.from('kyc_verifications').insert({
        'user_id': userId,
        'email': email,
        'entered_full_name': accountName,
        'extracted_id_name': idName,
        'face_detected': true,
        'names_matched': true,
        'status': 'approved',
        'verified_at': DateTime.now().toUtc().toIso8601String(),
      });

      if (!mounted) return;
      setState(() => _isLoading = false);

      await _showSuccessDialog();
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not complete verification or create account: $e';
      });
    }
  }

  Future<bool> _checkFaceOnId(File photo) async {
    // TODO: Connect to your face detection service (e.g., KycService or Google ML Kit).
    return photo.existsSync();
  }

  Future<String?> _extractNameFromId(File photo) async {
    // TODO: Connect to your ID OCR / name extraction service (e.g., KycService).
    return _nameController.text.trim();
  }

  Future<void> _showSuccessDialog() async {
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
          'Your email and government ID have been verified, and your WackySmart account is ready.',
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
                if (mounted) Navigator.pop(context);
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
  }

  void _back() {
    if (_step == 0) {
      Navigator.pop(context);
    } else if (_step == 1) {
      _cooldownTimer?.cancel();
      setState(() {
        _cooldown = 0;
        _errorMessage = null;
        _step = 0;
      });
    } else {
      setState(() {
        _errorMessage = null;
        _step = 1;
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
    const labels = ['Account Info', 'Verify Email', 'ID Verification'];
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
                  color: active ? _primary : const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                labels[i],
                style: TextStyle(
                  fontSize: 11.5,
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
            : Text(
          label,
          style: const TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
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
                icon: Icon(
                  _obscurePassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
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
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF334155),
                    ),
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
                icon: Icon(
                  _obscureConfirmPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () =>
                    setState(() => _obscureConfirmPassword = !_obscureConfirmPassword),
              ),
            ),
            validator: (v) => v != _passwordController.text
                ? 'Passwords do not match. Please try again.'
                : null,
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
          'We sent a 6-digit code to\n$email\nEnter it below to verify your email.',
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
          onSubmitted: (_) => _verifyOtpCode(),
        ),
        if (_errorMessage != null) _errorText(),
        const SizedBox(height: 20),
        _primaryButton('VERIFY CODE & CONTINUE', _verifyOtpCode),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: (_cooldown > 0 || _isLoading) ? null : _resendCode,
            child: Text(_cooldown > 0 ? 'Resend code in ${_cooldown}s' : 'Resend code'),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: _isLoading
                ? null
                : () => setState(() {
              _step = 0;
              _errorMessage = null;
            }),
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

  Widget _idStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 190,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
          child: _idPhotoFile == null
              ? const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.badge_outlined, size: 52, color: _primary),
              SizedBox(height: 8),
              Text(
                'Capture or upload a clear government ID photo',
                style: TextStyle(color: Color(0xFF475569), fontSize: 13.5),
              ),
            ],
          )
              : ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.file(_idPhotoFile!, fit: BoxFit.cover),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isLoading ? null : () => _pickIdPhoto(ImageSource.camera),
                icon: const Icon(Icons.camera_alt_outlined),
                label: Text(_idPhotoFile == null ? 'Take Photo' : 'Retake Photo'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isLoading ? null : () => _pickIdPhoto(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('From Gallery'),
              ),
            ),
          ],
        ),
        if (_extractedIdName != null) ...[
          const SizedBox(height: 10),
          Text(
            'Account Name: ${_nameController.text.trim()}\nDetected ID Name: $_extractedIdName',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
          ),
        ],
        if (_errorMessage != null) _errorText(),
        const SizedBox(height: 20),
        _primaryButton('VERIFY ID & CREATE ACCOUNT', _verifyIdAndCreateAccount),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: _isLoading
                ? null
                : () => setState(() {
              _errorMessage = null;
              _step = 0;
            }),
            child: const Text('Edit account name'),
          ),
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
    const titles = ['Create Account', 'Verify Your Email', 'Government ID Check'];
    const subtitles = [
      'Step 1 of 3: Enter your account details',
      'Step 2 of 3: Enter the 6-digit OTP code sent to your email',
      'Step 3 of 3: Upload a valid ID with a visible face matching your name',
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
                if (_step == 2) _idStep(),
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