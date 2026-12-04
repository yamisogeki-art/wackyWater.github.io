import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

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
  static const _idTypes = [
    'Philippine National ID (PhilSys)',
    "Driver's License",
    'Passport',
    'UMID',
    'Postal ID',
    "Voter's ID",
    'PRC ID',
  ];

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _codeController = TextEditingController();
  final _picker = ImagePicker();

  // 0 = account info, 1 = email OTP, 2 = ID + selfies
  int _step = 0;

  int _cooldown = 0;
  Timer? _cooldownTimer;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  String? _errorMessage;

  String? _emailToken; // proof the email was verified (sent to register-customer)

  String _idType = _idTypes.first;
  File? _idPhoto;
  File? _selfie;
  File? _smile;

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

  // Password strength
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

  // Step 0 -> 1: validate account info and send the signup OTP
  Future<void> _nextFromAccount() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_isPasswordStrong) {
      setState(() => _errorMessage =
      'Please meet all strong password requirements before continuing.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final result = await KycService.sendEmailOtp(
      _emailController.text.trim().toLowerCase(),
      purpose: 'signup',
    );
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

    final result = await KycService.sendEmailOtp(
      _emailController.text.trim().toLowerCase(),
      purpose: 'signup',
    );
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

  // Step 1 -> 2: verify the OTP and keep the token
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

    final result = await KycService.verifyEmailOtp(
      _emailController.text.trim().toLowerCase(),
      code,
      purpose: 'signup',
    );
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (!result.ok) {
      setState(() => _errorMessage = result.message);
      return;
    }

    _cooldownTimer?.cancel();
    setState(() {
      _emailToken = result.token;
      _cooldown = 0;
      _errorMessage = null;
      _step = 2;
    });
  }

  // Step 2: ID photo (face must be present)
  Future<void> _pickId(ImageSource source) async {
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 1600,
        imageQuality: 85,
      );
      if (picked == null) return;
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
      final file = File(picked.path);
      final r = await KycService.checkFace(file, FaceChallenge.idPhoto);
      if (!mounted) return;
      setState(() {
        _idPhoto = r.ok ? file : null;
        _errorMessage = r.ok
            ? null
            : 'We could not find a clear face photo on your ID. Retake it with the whole ID visible and no glare.';
      });
    } catch (e) {
      debugPrint('pickId failed: $e');
      if (mounted) {
        setState(() => _errorMessage = 'Could not read the ID photo. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Step 2: selfies (front camera only)
  Future<void> _takeSelfie(FaceChallenge challenge) async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        maxWidth: 1280,
        imageQuality: 85,
      );
      if (picked == null) return;
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
      final file = File(picked.path);
      final r = await KycService.checkFace(file, challenge);
      if (!mounted) return;
      setState(() {
        if (r.ok) {
          if (challenge == FaceChallenge.neutral) {
            _selfie = file;
          } else {
            _smile = file;
          }
        } else {
          _errorMessage = r.message;
        }
      });
    } catch (e) {
      debugPrint('selfie failed: $e');
      if (mounted) {
        setState(() => _errorMessage = 'Could not read the selfie. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Final step: the server compares faces + name and creates the account
  Future<void> _createAccount() async {
    if (_idPhoto == null || _selfie == null || _smile == null || _emailToken == null) {
      setState(() => _errorMessage = 'Please add your ID photo and both selfies.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final result = await KycService.registerCustomer(
      fullName: _nameController.text.trim(),
      email: _emailController.text.trim().toLowerCase(),
      password: _passwordController.text,
      idType: _idType,
      idImage: _idPhoto!,
      selfie: _selfie!,
      smileSelfie: _smile!,
      emailToken: _emailToken!,
    );
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (!result.ok) {
      setState(() => _errorMessage = result.message);
      return;
    }

    await _showSuccessDialog();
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

  // ---------- UI helpers ----------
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

  Widget _photoBox(File? f, String hint, IconData icon, double h) {
    return Container(
      height: h,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: f != null ? const Color(0xFF10B981) : const Color(0xFFCBD5E1),
          width: f != null ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: f != null
          ? Image.file(f, fit: BoxFit.cover, width: double.infinity)
          : Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: _primary),
            const SizedBox(height: 6),
            Text(
              hint,
              style: const TextStyle(color: Color(0xFF475569), fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Steps ----------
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
            decoration: _fieldDecoration('Full Name (as on your ID)', Icons.person_outline),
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
        DropdownButtonFormField<String>(
          initialValue: _idType,
          isExpanded: true,
          decoration: const InputDecoration(
            labelText: 'ID type',
            border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
            filled: true,
            fillColor: Colors.white,
          ),
          items: _idTypes
              .map((t) => DropdownMenuItem(
            value: t,
            child: Text(t, overflow: TextOverflow.ellipsis),
          ))
              .toList(),
          onChanged: _isLoading ? null : (v) => setState(() => _idType = v ?? _idType),
        ),
        const SizedBox(height: 14),
        _photoBox(_idPhoto, 'Capture or upload a clear ID photo', Icons.badge_outlined, 190),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isLoading ? null : () => _pickId(ImageSource.camera),
                icon: const Icon(Icons.camera_alt_outlined),
                label: Text(_idPhoto == null ? 'Take Photo' : 'Retake Photo'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _isLoading ? null : () => _pickId(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('From Gallery'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const Text('Neutral selfie', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        _photoBox(_selfie, 'Look straight at the camera', Icons.face_outlined, 150),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _isLoading ? null : () => _takeSelfie(FaceChallenge.neutral),
          icon: const Icon(Icons.photo_camera_front_outlined),
          label: Text(_selfie == null ? 'Take selfie' : 'Retake'),
        ),
        const SizedBox(height: 16),
        const Text('Smiling selfie', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        _photoBox(_smile, 'Give a clear smile', Icons.sentiment_satisfied_alt_outlined, 150),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _isLoading ? null : () => _takeSelfie(FaceChallenge.smile),
          icon: const Icon(Icons.photo_camera_front_outlined),
          label: Text(_smile == null ? 'Take selfie' : 'Retake'),
        ),
        if (_errorMessage != null) _errorText(),
        const SizedBox(height: 20),
        _primaryButton('VERIFY & CREATE ACCOUNT', _createAccount),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: _isLoading
                ? null
                : () => setState(() {
              _errorMessage = null;
              _step = 0;
            }),
            child: const Text('Edit account details'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    const titles = ['Create Account', 'Verify Your Email', 'Government ID Check'];
    const subtitles = [
      'Step 1 of 3: Enter your account details',
      'Step 2 of 3: Enter the 6-digit OTP code sent to your email',
      'Step 3 of 3: Add your ID and two selfies. Your face must match the ID.',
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