import 'package:flutter/material.dart';
import '../../services/translations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/language_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/validators.dart';
import '../../widgets/water_ripple_scaffold.dart';

/// Keep in step with `version:` in pubspec.yaml (or read it with package_info_plus).
const String kAppVersion = '1.4.0+18';

class CustomerSettingsScreen extends StatefulWidget {
  const CustomerSettingsScreen({super.key});

  @override
  State<CustomerSettingsScreen> createState() => _CustomerSettingsScreenState();
}

class _CustomerSettingsScreenState extends State<CustomerSettingsScreen> {
  final _db = Supabase.instance.client;
  String? _fullName;
  String? _phone;
  bool _isLoading = true;

  String? get _email => _db.auth.currentUser?.email;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final userId = _db.auth.currentUser?.id;
    if (userId == null) {
      setState(() => _isLoading = false);
      return;
    }

    try {
      final row = await _db.from('profiles').select('full_name, phone').eq('id', userId).single();
      if (mounted) {
        setState(() {
          _fullName = row['full_name'] as String?;
          _phone = row['phone'] as String?;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _editAccountDialog() async {
    final nameC = TextEditingController(text: _fullName ?? '');
    final phoneC = TextEditingController(text: _phone ?? '');

    final updated = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(tr('Edit Account Details'), style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameC,
              decoration: InputDecoration(labelText: tr('Full Name'), border: OutlineInputBorder()),
            ),
            SizedBox(height: 12),
            TextField(
              controller: phoneC,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(labelText: tr('Phone Number'), border: OutlineInputBorder()),
            ),
            SizedBox(height: 12),
            InputDecorator(
              decoration: InputDecoration(labelText: tr('Email Address'), border: OutlineInputBorder()),
              child: Text(_email ?? tr('No email'), style: TextStyle(color: Colors.black54)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(tr('Cancel'), style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () async {
              final nameErr = InputValidators.lettersOnly(nameC.text, fieldName: tr('Full name'));
              final phoneErr = InputValidators.optionalPhone(phoneC.text);
              if (nameErr != null || phoneErr != null) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content: Text(nameErr ?? phoneErr!)));
                return;
              }
              try {
                // Server function: can change name and phone, never the role.
                await _db.rpc('update_my_profile', params: {
                  'p_full_name': nameC.text.trim(),
                  'p_phone': phoneC.text.trim(),
                });
                if (dialogContext.mounted) Navigator.pop(dialogContext, true);
              } catch (e) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext)
                      .showSnackBar(SnackBar(content: Text(tr('Could not save: {0}', [friendlyError(e)]))));
                }
              }
            },
            child: Text(tr('Save Changes'), style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    nameC.dispose();
    phoneC.dispose();

    if (updated == true) {
      await _loadProfile();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Color(0xFF10B981), content: Text(tr('Account details updated successfully.'))),
        );
      }
    }
  }

  void _showInfoModal(String title, String content) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title, style: TextStyle(fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(child: Text(content, style: TextStyle(fontSize: 13.5, height: 1.4))),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c),
            child: Text(tr('Close')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLanguage>(
      valueListenable: LanguageService.currentLanguage,
      builder: (context, currentLang, _) {
        return WaterRippleScaffold(
          appBar: AppBar(title: Text(LanguageService.t('settings'))),
          body: _isLoading
              ? Center(child: CircularProgressIndicator())
              : ListView(
                  padding: EdgeInsets.all(20),
                  children: [
                    // SECTION 1: ACCOUNT
                    _sectionHeader(LanguageService.t('account')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: Icon(Icons.person_outline, color: AppColors.primary),
                            title: Text(tr('Account Name'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_fullName ?? tr('Customer Name'), style: TextStyle(color: Color(0xFF64748B))),
                            trailing: Icon(Icons.edit, size: 18, color: AppColors.primary),
                            onTap: _editAccountDialog,
                          ),
                          Divider(height: 1),
                          ListTile(
                            leading: Icon(Icons.phone_outlined, color: AppColors.primary),
                            title: Text(tr('Phone Number'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_phone ?? tr('No phone set'), style: TextStyle(color: Color(0xFF64748B))),
                            trailing: Icon(Icons.edit, size: 18, color: AppColors.primary),
                            onTap: _editAccountDialog,
                          ),
                          Divider(height: 1),
                          ListTile(
                            leading: Icon(Icons.email_outlined, color: AppColors.primary),
                            title: Text(tr('Email Address'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_email ?? tr('No email'), style: TextStyle(color: Color(0xFF64748B))),
                          ),
                        ],
                      ),
                    ),

                    SizedBox(height: 24),

                    // SECTION 3: PREFERENCES
                    _sectionHeader(LanguageService.t('preferences')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: Icon(Icons.translate_outlined, color: AppColors.primary),
                            title: Text(tr('Language'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(
                              currentLang == AppLanguage.english
                                  ? tr('English')
                                  : currentLang == AppLanguage.tagalog
                                      ? tr('Tagalog')
                                      : tr('Bisaya'),
                              style: TextStyle(color: Color(0xFF64748B)),
                            ),
                            trailing: DropdownButton<AppLanguage>(
                              value: currentLang,
                              underline: SizedBox.shrink(),
                              items: [
                                DropdownMenuItem(value: AppLanguage.english, child: Text(tr('English'))),
                                DropdownMenuItem(value: AppLanguage.tagalog, child: Text(tr('Tagalog'))),
                                DropdownMenuItem(value: AppLanguage.bisaya, child: Text(tr('Bisaya'))),
                              ],
                              onChanged: (v) {
                                if (v != null) LanguageService.currentLanguage.value = v;
                              },
                            ),
                          ),
                          Divider(height: 1),
                          ValueListenableBuilder<AppFontSize>(
                            valueListenable: LanguageService.currentFontSize,
                            builder: (context, fontSize, _) {
                              return ListTile(
                                leading: Icon(Icons.format_size_outlined, color: AppColors.primary),
                                title: Text(tr('Font Size'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                subtitle: Text(tr('${fontSize.name[0].toUpperCase()}${fontSize.name.substring(1)}').toUpperCase(), style: TextStyle(color: Color(0xFF64748B))),
                                trailing: DropdownButton<AppFontSize>(
                                  value: fontSize,
                                  underline: SizedBox.shrink(),
                                  items: [
                                    DropdownMenuItem(value: AppFontSize.small, child: Text(tr('Small'))),
                                    DropdownMenuItem(value: AppFontSize.medium, child: Text(tr('Medium'))),
                                    DropdownMenuItem(value: AppFontSize.large, child: Text(tr('Large'))),
                                  ],
                                  onChanged: (v) {
                                    if (v != null) LanguageService.currentFontSize.value = v;
                                  },
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),

                    SizedBox(height: 24),

                    // SECTION 4: LEGAL & INFO
                    _sectionHeader(LanguageService.t('legal_info')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: Icon(Icons.description_outlined, color: AppColors.primary),
                            title: Text(LanguageService.t('terms'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('terms'),
                              tr('Terms of Service:\n\n1. Water refills ordered through Wacky Water are delivered to your saved address within our service area (Tungawan, and the covered barangays of R.T. Lim and Ipil).\n2. The delivery fee is charged per gallon and depends on your town (Tungawan, R.T. Lim or Ipil). The price shown before you confirm is the price you pay.\n3. Payment is cash on delivery.\n4. You may cancel an order while it is still pending (before a driver is assigned).'),
                            ),
                          ),
                          Divider(height: 1),
                          ListTile(
                            leading: Icon(Icons.privacy_tip_outlined, color: AppColors.primary),
                            title: Text(LanguageService.t('privacy'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('privacy'),
                              tr('Privacy Notice (Data Privacy Act of 2012, RA 10173)\n\nWhat we collect: your name, email, mobile number, saved delivery addresses and their map location, order and payment history, household details you choose to enter, and, during account verification, a photo of your ID and a check that a face appears in your photo.\n\nWhy: to deliver your orders, contact you about them, verify accounts, and forecast how much water the station needs. Forecasts use totals per day and per barangay, not your personal details.\n\nWho sees it: station staff and the driver assigned to your order (name, phone and address only). We do not sell or share your data.\n\nHow long: while your account is active, and sales records as long as the law requires.\n\nYour rights: you may ask to see, correct or delete your data by contacting the station.'),
                            ),
                          ),
                          Divider(height: 1),
                          ListTile(
                            leading: Icon(Icons.info_outline, color: AppColors.primary),
                            title: Text(LanguageService.t('about'), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('about'),
                              tr('About Wacky Water App:\n\nVersion: {0}\nStation: Libertad, Tungawan, Zamboanga Sibugay\n\nWacky Water brings purified water refills to your doorstep, with delivery scheduling by barangay and machine-learning forecasts of daily demand for the station.', [kAppVersion]),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8.0, left: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF64748B), letterSpacing: 0.8),
      ),
    );
  }

  BoxDecoration _cardBoxDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: Color(0xFFE2E8F0)),
      boxShadow: [BoxShadow(color: Color(0x08000000), blurRadius: 6, offset: Offset(0, 2))],
    );
  }
}
