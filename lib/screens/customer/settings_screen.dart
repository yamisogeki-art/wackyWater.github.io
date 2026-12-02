import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/language_service.dart';
import '../../theme/app_colors.dart';
import '../../widgets/water_ripple_scaffold.dart';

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
        title: const Text('Edit Account Details', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameC,
              decoration: const InputDecoration(labelText: 'Full Name', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: phoneC,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: 'Phone Number', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            InputDecorator(
              decoration: const InputDecoration(labelText: 'Email Address', border: OutlineInputBorder()),
              child: Text(_email ?? 'No email', style: const TextStyle(color: Colors.black54)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () async {
              final userId = _db.auth.currentUser?.id;
              if (userId != null) {
                await _db.from('profiles').update({
                  'full_name': nameC.text.trim(),
                  'phone': phoneC.text.trim().isEmpty ? null : phoneC.text.trim(),
                }).eq('id', userId);
              }
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            },
            child: const Text('Save Changes', style: TextStyle(fontWeight: FontWeight.bold)),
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
          const SnackBar(backgroundColor: Color(0xFF10B981), content: Text('Account details updated successfully.')),
        );
      }
    }
  }

  void _showInfoModal(String title, String content) {
    showDialog(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        content: SingleChildScrollView(child: Text(content, style: const TextStyle(fontSize: 13.5, height: 1.4))),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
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
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    // SECTION 1: ACCOUNT
                    _sectionHeader(LanguageService.t('account')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.person_outline, color: AppColors.primary),
                            title: const Text('Account Name', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_fullName ?? 'Customer Name', style: const TextStyle(color: Color(0xFF64748B))),
                            trailing: const Icon(Icons.edit, size: 18, color: AppColors.primary),
                            onTap: _editAccountDialog,
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.phone_outlined, color: AppColors.primary),
                            title: const Text('Phone Number', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_phone ?? 'No phone set', style: const TextStyle(color: Color(0xFF64748B))),
                            trailing: const Icon(Icons.edit, size: 18, color: AppColors.primary),
                            onTap: _editAccountDialog,
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.email_outlined, color: AppColors.primary),
                            title: const Text('Email Address', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(_email ?? 'No email', style: const TextStyle(color: Color(0xFF64748B))),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 24),

                    // SECTION 2: NOTIFICATIONS
                    _sectionHeader(LanguageService.t('notifications')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: LanguageService.pushNotificationsEnabled,
                        builder: (context, enabled, _) {
                          return SwitchListTile(
                            secondary: const Icon(Icons.notifications_active_outlined, color: AppColors.primary),
                            title: const Text('Push Notifications', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: const Text('Reorder reminders, announcements, and order status updates', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                            value: enabled,
                            activeTrackColor: const Color(0xFF0284C7),
                            onChanged: (v) => LanguageService.pushNotificationsEnabled.value = v,
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 24),

                    // SECTION 3: PREFERENCES
                    _sectionHeader(LanguageService.t('preferences')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.translate_outlined, color: AppColors.primary),
                            title: const Text('Language', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            subtitle: Text(
                              currentLang == AppLanguage.english
                                  ? 'English'
                                  : currentLang == AppLanguage.tagalog
                                      ? 'Tagalog'
                                      : 'Bisaya',
                              style: const TextStyle(color: Color(0xFF64748B)),
                            ),
                            trailing: DropdownButton<AppLanguage>(
                              value: currentLang,
                              underline: const SizedBox.shrink(),
                              items: const [
                                DropdownMenuItem(value: AppLanguage.english, child: Text('English')),
                                DropdownMenuItem(value: AppLanguage.tagalog, child: Text('Tagalog')),
                                DropdownMenuItem(value: AppLanguage.bisaya, child: Text('Bisaya')),
                              ],
                              onChanged: (v) {
                                if (v != null) LanguageService.currentLanguage.value = v;
                              },
                            ),
                          ),
                          const Divider(height: 1),
                          ValueListenableBuilder<AppFontSize>(
                            valueListenable: LanguageService.currentFontSize,
                            builder: (context, fontSize, _) {
                              return ListTile(
                                leading: const Icon(Icons.format_size_outlined, color: AppColors.primary),
                                title: const Text('Font Size', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                                subtitle: Text(fontSize.name.toUpperCase(), style: const TextStyle(color: Color(0xFF64748B))),
                                trailing: DropdownButton<AppFontSize>(
                                  value: fontSize,
                                  underline: const SizedBox.shrink(),
                                  items: const [
                                    DropdownMenuItem(value: AppFontSize.small, child: Text('Small')),
                                    DropdownMenuItem(value: AppFontSize.medium, child: Text('Medium')),
                                    DropdownMenuItem(value: AppFontSize.large, child: Text('Large')),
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

                    const SizedBox(height: 24),

                    // SECTION 4: LEGAL & INFO
                    _sectionHeader(LanguageService.t('legal_info')),
                    Container(
                      decoration: _cardBoxDecoration(),
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.description_outlined, color: AppColors.primary),
                            title: Text(LanguageService.t('terms'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('terms'),
                              'Terms of Service:\n\n1. Water refills ordered through Wacky Water are delivered directly to verified customer locations.\n2. Delivery fee is computed based on distance from Libertad hub.\n3. Orders may be cancelled prior to driver assignment.',
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.privacy_tip_outlined, color: AppColors.primary),
                            title: Text(LanguageService.t('privacy'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('privacy'),
                              'Privacy Policy:\n\nYour account information, saved addresses, contact numbers, and delivery history are kept confidential and used solely for delivering pure water refills and calculating station demand forecasts.',
                            ),
                          ),
                          const Divider(height: 1),
                          ListTile(
                            leading: const Icon(Icons.info_outline, color: AppColors.primary),
                            title: Text(LanguageService.t('about'), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _showInfoModal(
                              LanguageService.t('about'),
                              'About Wacky Water App:\n\nVersion: 1.3.0+14\nStation: Libertad, Tungawan, Zamboanga Sibugay\n\nWacky Water brings purified water refills straight to your doorstep with live route scheduling and machine learning demand forecasting.',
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
      padding: const EdgeInsets.only(bottom: 8.0, left: 4),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF64748B), letterSpacing: 0.8),
      ),
    );
  }

  BoxDecoration _cardBoxDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0xFFE2E8F0)),
      boxShadow: const [BoxShadow(color: Color(0x08000000), blurRadius: 6, offset: Offset(0, 2))],
    );
  }
}
