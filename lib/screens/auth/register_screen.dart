import 'dart:async';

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

  static const _termsAndConditionsText = '''
Please read these terms carefully before creating an account. By checking the box at the end, you confirm that you have read, understood, and agreed to them.

1. About the Service
This application is operated by Wacky Water Delivery Refilling Station, Libertad, Tungawan, Zamboanga Sibugay. It allows customers to register, place orders for water refills or new gallons, choose pickup or delivery, and track their orders.

2. Account Registration
You must provide true, accurate, and complete information, including your name, contact number, and delivery address.
You must verify your account as required by the Station. An unverified account may not be able to place orders.
You may only create one account for yourself. You are responsible for keeping your login details secret and for all activity under your account.
Please keep your information up to date so your orders can be delivered correctly.

3. Placing Orders
An order is confirmed only after the Station accepts it. The Station may decline or cancel an order if stock, riders, or the delivery area are not available.
Orders must be genuine. Fake, prank, or repeated duplicate orders are not allowed. The system checks for these, and the Station may suspend or remove accounts that submit them.
You must indicate whether you are exchanging an empty gallon or buying a new one. Please make sure the empty gallon is available when the rider arrives.

4. Delivery and Location
The delivery fee is calculated automatically based on the distance between the Station and the delivery location you set. The fee is shown before you confirm your order.
You agree to let the app use the location you set so that your order can be assigned to a rider and delivered. Please make sure the pin and address are correct and that someone can receive the order.
Delivery times are estimates and may change because of weather, road conditions, or high demand.
If the rider cannot reach you or the address is wrong, the Station may cancel the order, and you may be asked to reorder.

5. Payment
Payment may be made in cash or through Cash-on-Delivery (COD), as available in the app.
For COD, you must pay the full amount, including the delivery fee, to the rider upon delivery. Riders record the payment and later hand it over to the Station.
Repeated refusal to pay for confirmed orders may lead to restrictions on COD or suspension of your account.

6. Cancellations and Concerns
You may cancel an order before the rider has picked it up. Once the order is out for delivery, cancellation may no longer be possible.
If you have a problem with your order, such as wrong quantity or damaged gallons, please report it to the Station as soon as possible.

7. Data Privacy
The Station collects and uses your personal information in accordance with the Data Privacy Act of 2012 (Republic Act No. 10173).

What we collect: your name, contact number, address, location pin, order history, and payment status.
Why we collect it: to verify your account, process and deliver your orders, record payments, prevent fake orders, and improve our service.
Demand forecasting: order records are also used to study and forecast water demand. For this purpose, the data are used in summary form and are not shared in a way that identifies you.
Who can see it: only authorized Station staff and the rider assigned to your order, and only as needed to complete the delivery.
Your rights: you may ask to see, correct, or delete your information, or withdraw your consent, by contacting the Station.
Your information is not sold to third parties.

8. Acceptable Use
You agree not to give false information, misuse another person's account, harass riders or staff, or try to damage or interfere with the system.

9. Suspension and Termination
The Station may suspend or close an account that breaks these terms. You may ask to close your account at any time.

10. Changes to These Terms
The Station may update these terms. Continued use of the app after changes means you accept the updated terms.

11. Contact
For questions or requests about these terms or your data, contact the Station at: 09566481160 / montigojabber5@gmail.com''';

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _codeController = TextEditingController();
  final _picker = ImagePicker();

  int _step = 0; // 0 = account info, 1 = email OTP, 2 = valid ID
  int _cooldown = 0;
  Timer? _cooldownTimer;
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _acceptedTerms = false;
  String? _errorMessage;
  String? _emailToken;

  String _idType = _idTypes.first;
  XFile? _idPhoto; // works on phones and on the web (dart:io File does not)
  Uint8List? _idPhotoBytes;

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
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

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

  String _normalizePhoneNumber(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\s\-()]'), '');
    if (cleaned.startsWith('+63')) return '0${cleaned.substring(3)}';
    if (cleaned.startsWith('63') && cleaned.length == 12) {
      return '0${cleaned.substring(2)}';
    }
    return cleaned;
  }

  String? _validatePhoneNumber(String? value) {
    final raw = value?.trim() ?? '';
    if (raw.isEmpty) {
      return 'Please enter your mobile number.';
    }
    final normalized = _normalizePhoneNumber(raw);
    if (!RegExp(r'^09\d{9}$').hasMatch(normalized)) {
      return 'Enter a valid 11-digit mobile number (e.g., 09XXXXXXXXX).';
    }
    return null;
  }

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

  Future<void> _nextFromAccount() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (!_acceptedTerms) {
      setState(() => _errorMessage =
      'Please check the box to agree to the Terms and Conditions first.');
      return;
    }
    if (!_isPasswordStrong) {
      setState(() => _errorMessage =
      'Please meet all strong password requirements before continuing.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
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
      _startCooldown(result.waitSeconds ?? 60);
      setState(() => _step = 1);
    } catch (e) {
      debugPrint('signup sendOtp failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to send OTP code. Please try again.';
      });
    }
  }

  Future<void> _resendCode() async {
    if (_cooldown > 0 || _isLoading) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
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
      _startCooldown(result.waitSeconds ?? 60);
    } catch (e) {
      debugPrint('signup resendCode failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to resend OTP code. Please try again.';
      });
    }
  }

  Future<void> _verifySignupOtp() async {
    final code = _codeController.text.trim();
    if (code.length != 6) {
      setState(() => _errorMessage = 'Enter the 6-digit code sent to your email.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final result = await KycService.verifyEmailOtp(
        _emailController.text.trim().toLowerCase(),
        code,
        purpose: 'signup',
      );
      if (!mounted) return;
      setState(() => _isLoading = false);

      if (!result.ok || result.token == null || result.token!.isEmpty) {
        setState(() => _errorMessage =
        result.message.isNotEmpty ? result.message : 'Invalid or expired OTP code.');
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
      debugPrint('signup verifyOtp failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to verify OTP code. Please try again.';
      });
    }
  }

  Future<void> _pickIdImage(ImageSource source) async {
    try {
      final picked = await _picker.pickImage(
        source: source,
        imageQuality: 80,
        maxWidth: 1280,
      );
      if (picked != null && mounted) {
        final bytes = await picked.readAsBytes();
        if (!mounted) return;
        setState(() {
          _errorMessage = null;
          _idPhoto = picked;
          _idPhotoBytes = bytes;
        });
      }
    } catch (e) {
      debugPrint('pickIdImage failed: $e');
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not capture or select ID photo.');
    }
  }

  Future<void> _showTermsDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Terms and Conditions'),
        content: const SingleChildScrollView(
          child: Text(
            _termsAndConditionsText,
            style: TextStyle(fontSize: 13, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _primary,
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              setState(() {
                _acceptedTerms = true;
                _errorMessage = null;
              });
              Navigator.pop(ctx);
            },
            child: const Text('Accept'),
          ),
        ],
      ),
    );
  }

  /// "I have read and agree…" box. Sending the email code and creating the
  /// account are both blocked until it is checked.
  Widget _buildTermsCheckbox() {
    final checked = _acceptedTerms;
    return Container(
      decoration: BoxDecoration(
        color: checked ? const Color(0xFFF0FDF4) : const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: checked ? const Color(0xFF16A34A) : const Color(0xFFF59E0B),
          width: 1.5,
        ),
      ),
      padding: const EdgeInsets.fromLTRB(4, 6, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: _isLoading
                ? null
                : () => setState(() {
                      _acceptedTerms = !_acceptedTerms;
                      _errorMessage = null;
                    }),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: checked,
                  activeColor: const Color(0xFF16A34A),
                  onChanged: _isLoading
                      ? null
                      : (val) => setState(() {
                            _acceptedTerms = val ?? false;
                            _errorMessage = null;
                          }),
                ),
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'I have read and agree to the Terms and Conditions and the Data Privacy Notice.',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _isLoading ? null : _showTermsDialog,
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text(
                'Read the Terms and Conditions',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  decoration: TextDecoration.underline,
                ),
              ),
              style: TextButton.styleFrom(foregroundColor: _primary),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submitRegistration() async {
    if (_emailToken == null || _emailToken!.isEmpty) {
      setState(() {
        _errorMessage = 'Please verify your email OTP first.';
        _step = 1;
      });
      return;
    }
    if (_idPhoto == null) {
      setState(() => _errorMessage = 'Please provide a clear photo of your valid ID.');
      return;
    }
    if (!_acceptedTerms) {
      setState(() =>
      _errorMessage = 'Please read and accept the Terms and Conditions.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final normalizedPhone = _normalizePhoneNumber(_phoneController.text);
      final email = _emailController.text.trim().toLowerCase();
      final fullName = _nameController.text.trim();

      debugPrint(
        'Ready to register: $fullName | $email | $normalizedPhone | $_idType | ${_idPhoto!.path}',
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
              Icon(Icons.check_circle_rounded, color: Color(0xFF10B981), size: 58),
              SizedBox(height: 10),
              Text(
                'Registration Submitted',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
              ),
            ],
          ),
          content: const Text(
            'Your account details and valid ID have been submitted.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, color: Color(0xFF475569)),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.pop(dialogContext);
                  if (mounted) Navigator.pop(context);
                },
                child: const Text('Back to Login'),
              ),
            ),
          ],
        ),
      );
    } catch (e) {
      debugPrint('registerCustomer failed: $e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not complete registration. Please try again.';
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

  Widget _buildIdPickerCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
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
            'Valid ID Photo',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 2),
          const Text(
            'Make sure all text and corners are clear and readable.',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 10),
          if (_idPhotoBytes != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                _idPhotoBytes!,
                height: 160,
                width: double.infinity,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _pickIdImage(ImageSource.camera),
                  icon: const Icon(Icons.camera_alt_outlined, size: 18),
                  label: const Text('Camera'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _isLoading
                      ? null
                      : () => _pickIdImage(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined, size: 18),
                  label: const Text('Gallery'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stepIndicator() {
    const labels = ['Account', 'Verify OTP', 'Valid ID'];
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
    backgroundColor: _primary,
    foregroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(title: const Text('Create Account')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _stepIndicator(),
              const SizedBox(height: 22),
              if (_step == 0)
                Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Customer Registration',
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Enter your details to receive a 6-digit verification code.',
                        style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
                      ),
                      const SizedBox(height: 18),
                      TextFormField(
                        controller: _nameController,
                        textCapitalization: TextCapitalization.words,
                        decoration: InputDecoration(
                          labelText: 'Full Name',
                          prefixIcon: const Icon(Icons.person_outline),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        validator: (v) => (v == null || v.trim().isEmpty)
                            ? 'Please enter your full name.'
                            : null,
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _phoneController,
                        keyboardType: TextInputType.phone,
                        decoration: InputDecoration(
                          labelText: 'Mobile Number (09XXXXXXXXX)',
                          prefixIcon: const Icon(Icons.phone_outlined),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        validator: _validatePhoneNumber,
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _emailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: InputDecoration(
                          labelText: 'Email Address',
                          prefixIcon: const Icon(Icons.email_outlined),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        validator: (v) => InputValidators.email(v),
                      ),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          prefixIcon: const Icon(Icons.lock_outline),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                            onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                        validator: (v) => InputValidators.password(v),
                      ),
                      if (_passwordController.text.isNotEmpty) ...[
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
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _confirmController,
                        obscureText: _obscureConfirmPassword,
                        decoration: InputDecoration(
                          labelText: 'Confirm Password',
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
                        validator: (v) => v != _passwordController.text
                            ? 'Passwords do not match.'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      _buildTermsCheckbox(),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 52,
                        child: ElevatedButton(
                          style: _buttonStyle,
                          // Blocked until the Terms box is checked.
                          onPressed: (_isLoading || !_acceptedTerms)
                              ? null
                              : _nextFromAccount,
                          child: _loadingOr('SEND VERIFICATION CODE'),
                        ),
                      ),
                      if (!_acceptedTerms) ...[
                        const SizedBox(height: 6),
                        const Text(
                          'Check the box above to agree to the Terms and Conditions before continuing.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                        ),
                      ],
                    ],
                  ),
                )
              else if (_step == 1) ...[
                const Icon(Icons.mark_email_read_outlined, size: 54, color: _primary),
                const SizedBox(height: 12),
                Text(
                  'We sent a 6-digit OTP to ${_emailController.text.trim().toLowerCase()}.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: Color(0xFF475569)),
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _codeController,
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
                  onSubmitted: (_) => _verifySignupOtp(),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  height: 52,
                  child: ElevatedButton(
                    style: _buttonStyle,
                    onPressed: _isLoading ? null : _verifySignupOtp,
                    child: _loadingOr('VERIFY CODE'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton(
                      onPressed: (_cooldown > 0 || _isLoading) ? null : _resendCode,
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
                      child: const Text('Edit Details'),
                    ),
                  ],
                ),
              ] else if (_step == 2) ...[
                const Text(
                  'Valid ID Verification',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Select your ID type and upload a clear photo of your valid ID.',
                  style: TextStyle(fontSize: 13, color: Color(0xFF64748B)),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: _idType,
                  decoration: InputDecoration(
                    labelText: 'Valid ID Type',
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  items: _idTypes
                      .map((type) => DropdownMenuItem(value: type, child: Text(type)))
                      .toList(),
                  onChanged: _isLoading
                      ? null
                      : (val) {
                    if (val != null) setState(() => _idType = val);
                  },
                ),
                const SizedBox(height: 16),
                _buildIdPickerCard(),
                const SizedBox(height: 4),
                _buildTermsCheckbox(),
                const SizedBox(height: 14),
                SizedBox(
                  height: 52,
                  child: ElevatedButton(
                    style: _buttonStyle,
                    // Account creation is also blocked without the Terms box.
                    onPressed: (_isLoading || !_acceptedTerms)
                        ? null
                        : _submitRegistration,
                    child: _loadingOr('COMPLETE REGISTRATION'),
                  ),
                ),
              ],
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
              const SizedBox(height: 22),
              Row(
                children: [
                  const Expanded(child: Divider()),
                  Container(
                    // white pill so it stays readable over the blue wave
                    margin: const EdgeInsets.symmetric(horizontal: 6),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Text(
                      'Already have an account?',
                      style: TextStyle(
                        fontSize: 14,
                        color: Color(0xFF334155),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Expanded(child: Divider()),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 50,
                child: OutlinedButton.icon(
                  onPressed: _isLoading ? null : () => Navigator.pop(context),
                  icon: const Icon(Icons.login),
                  label: const Text(
                    'LOG IN HERE',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _primary,
                    backgroundColor: const Color(0xFFE0F2FE),
                    side: const BorderSide(color: _primary, width: 2),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}