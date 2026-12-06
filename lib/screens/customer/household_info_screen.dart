import 'package:flutter/material.dart';
import '../../services/translations.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../widgets/app_inputs.dart';

/// Lets a customer record household details (size, average daily
/// consumption, how often they usually order, and their usual order
/// size) so the forecast/reminder features have something concrete to
/// work from per-customer, not just the aggregate daily totals.
///
/// One row per customer in `customer_household_info` - saving again
/// overwrites the existing row (upsert) rather than creating duplicates.
class HouseholdInfoScreen extends StatefulWidget {
  const HouseholdInfoScreen({super.key});

  @override
  State<HouseholdInfoScreen> createState() => _HouseholdInfoScreenState();
}

class _HouseholdInfoScreenState extends State<HouseholdInfoScreen> {
  final _formKey = GlobalKey<FormState>();
  final _peopleController = TextEditingController();
  final _consumptionController = TextEditingController();
  final _gallonsController = TextEditingController();
  int _frequencyDays = 7;

  bool _isLoading = true;
  bool _isSaving = false;

  static const _frequencyOptions = [3, 5, 7, 10, 14];

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  @override
  void dispose() {
    _peopleController.dispose();
    _consumptionController.dispose();
    _gallonsController.dispose();
    super.dispose();
  }

  Future<void> _loadExisting() async {
    final customerId = Supabase.instance.client.auth.currentUser?.id;
    if (customerId == null) {
      setState(() => _isLoading = false);
      return;
    }
    try {
      final existing = await Supabase.instance.client
          .from('customer_household_info')
          .select()
          .eq('customer_id', customerId)
          .maybeSingle();

      if (existing != null && mounted) {
        // Zeros mean "not filled in yet", so leave those fields empty.
        final size = (existing['household_size'] as num?)?.toInt() ?? 0;
        final liters = (existing['avg_daily_consumption_liters'] as num?)?.toDouble() ?? 0;
        final gallons = (existing['usual_gallons_per_order'] as num?)?.toInt() ?? 0;
        final freq = (existing['order_frequency_days'] as num?)?.toInt();

        if (size > 0) _peopleController.text = size.toString();
        if (liters > 0) {
          _consumptionController.text =
              liters == liters.roundToDouble() ? liters.toInt().toString() : liters.toString();
        }
        if (gallons > 0) _gallonsController.text = gallons.toString();
        if (freq != null && _frequencyOptions.contains(freq)) {
          setState(() => _frequencyDays = freq);
        }
      }
    } catch (_) {
      // No existing row yet is expected for a first-time save.
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _saveInfo() async {
    if (!_formKey.currentState!.validate()) return;

    final customerId = Supabase.instance.client.auth.currentUser?.id;
    if (customerId == null) return;

    setState(() => _isSaving = true);

    try {
      await Supabase.instance.client.from('customer_household_info').upsert({
        'customer_id': customerId,
        'household_size': int.parse(_peopleController.text.trim()),
        'avg_daily_consumption_liters': double.parse(_consumptionController.text.trim()),
        'order_frequency_days': _frequencyDays,
        'usual_gallons_per_order': int.parse(_gallonsController.text.trim()),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'customer_id');

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Information saved successfully!'))),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Error saving information: {0}', [e]))),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(title: Text(tr('Household Information'))),
      body: _isLoading
          ? Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: EdgeInsets.all(24.0),
              child: Form(
                key: _formKey,
                autovalidateMode: AutovalidateMode.onUserInteraction,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr('Please provide your household details'),
                      style: TextStyle(fontSize: 15, color: AppColors.textMuted),
                    ),
                    SizedBox(height: 22),
                    _buildField(
                      label: tr('Number of People in House'),
                      what: tr('the number of people in your house'),
                      controller: _peopleController,
                      hint: 'e.g. 5',
                      max: 30,
                    ),
                    SizedBox(height: 18),
                    _buildField(
                      label: tr('Average Daily Water Consumption'),
                      what: tr('your daily water use in liters'),
                      controller: _consumptionController,
                      hint: 'e.g. 20',
                      suffixText: tr('Liters'),
                      isDecimal: true,
                      max: 500,
                    ),
                    SizedBox(height: 18),
                    FieldLabel(tr('How often do you order water?')),
                    DropdownButtonFormField<int>(
                      initialValue: _frequencyDays,
                      decoration: outlinedField(),
                      icon: Icon(Icons.keyboard_arrow_down),
                      items: _frequencyOptions
                          .map((d) => DropdownMenuItem(value: d, child: Text(tr('Every {0} days', [d]))))
                          .toList(),
                      onChanged: (val) {
                        if (val != null) setState(() => _frequencyDays = val);
                      },
                    ),
                    SizedBox(height: 18),
                    _buildField(
                      label: tr('Gallons per Order (usually)'),
                      what: tr('how many gallons you usually order'),
                      controller: _gallonsController,
                      hint: 'e.g. 5',
                      max: 50,
                    ),
                    _consistencyHint(),
                    SizedBox(height: 32),
                    SizedBox(
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _isSaving ? null : _saveInfo,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        child: _isSaving
                            ? SizedBox(
                                height: 20,
                                width: 20,
                                child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                              )
                            : Text(
                                tr('SAVE INFORMATION'),
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildField({
    required String label,
    required String what,
    required TextEditingController controller,
    required String hint,
    String? suffixText,
    bool isDecimal = false,
    required num max,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FieldLabel(label),
        TextFormField(
          controller: controller,
          keyboardType: isDecimal
              ? TextInputType.numberWithOptions(decimal: true)
              : TextInputType.number,
          inputFormatters: [
            isDecimal
                ? FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}'))
                : FilteringTextInputFormatter.digitsOnly,
          ],
          decoration: outlinedField(hint: hint, suffixText: suffixText),
          onChanged: (_) => setState(() {}),
          validator: (v) {
            final text = v?.trim() ?? '';
            if (text.isEmpty) return tr('Please enter {0}', [what]);
            if (isDecimal) {
              final n = double.tryParse(text);
              if (n == null || n <= 0) return tr('Enter an amount greater than 0');
              if (n > max) return tr('That seems too high (max {0})', [max]);
            } else {
              final n = int.tryParse(text);
              if (n == null || n < 1) return tr('Enter a number of 1 or more');
              if (n > max) return tr('That seems too high (max {0})', [max]);
            }
            return null;
          },
        ),
      ],
    );
  }

  /// One refill gallon (5-gal container) holds about 18.9 liters. If daily use
  /// and order habits disagree a lot, gently point it out.
  Widget _consistencyHint() {
    final liters = double.tryParse(_consumptionController.text.trim());
    final gallons = int.tryParse(_gallonsController.text.trim());
    if (liters == null || gallons == null || liters <= 0 || gallons <= 0) return SizedBox.shrink();
    final impliedDaily = gallons * 18.9 / _frequencyDays;
    final ratio = impliedDaily / liters;
    if (ratio > 0.5 && ratio < 2) return SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(top: 10),
      child: Text(
        tr('{0} gallons every {1} days is about {2} liters a day, but you entered {3} liters. Please check both numbers.', [gallons, _frequencyDays, impliedDaily.toStringAsFixed(0), liters.toStringAsFixed(0)]),
        style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
      ),
    );
  }
}
