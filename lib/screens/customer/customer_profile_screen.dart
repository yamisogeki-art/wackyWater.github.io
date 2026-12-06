import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/language_service.dart';
import '../../widgets/logout_confirm.dart';
import '../../theme/app_colors.dart';
import '../../utils/validators.dart';
import 'household_info_screen.dart';
import 'saved_locations_screen.dart';
import 'settings_screen.dart';

class CustomerProfileScreen extends StatefulWidget {
  const CustomerProfileScreen({super.key});

  @override
  State<CustomerProfileScreen> createState() => _CustomerProfileScreenState();
}

class _CustomerProfileScreenState extends State<CustomerProfileScreen> {
  String? _fullName;
  String? _phone;
  bool _isLoading = true;

  String? get _email => Supabase.instance.client.auth.currentUser?.email;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) {
      setState(() => _isLoading = false);
      return;
    }
    Map<String, dynamic>? row;
    try {
      row = await Supabase.instance.client.from('profiles').select('full_name, phone').eq('id', userId).maybeSingle();
    } catch (e) {
      debugPrint('Could not load profile: $e');
    }
    if (!mounted) return;
    setState(() {
      _fullName = row?['full_name'] as String?;
      _phone = row?['phone'] as String?;
      _isLoading = false;
    });
  }

  Future<void> _editPhone() async {
    final controller = TextEditingController(text: _phone ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Contact number'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.phone,
          autofocus: true,
          decoration: const InputDecoration(hintText: '09171234567'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    if (value == null) return;

    final phoneErr = InputValidators.optionalPhone(value);
    if (phoneErr != null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(phoneErr)));
      return;
    }
    final phoneVal = value.isEmpty ? null : value.replaceAll(RegExp(r'[\s-]'), '');

    try {
      await Supabase.instance.client.rpc('update_my_profile', params: {'p_phone': phoneVal ?? ''});
      if (mounted) {
        setState(() => _phone = phoneVal);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Contact number saved successfully.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save contact number: ${friendlyError(e)}')),
        );
      }
    }
  }

  Widget _tile({required IconData icon, required String title, String? subtitle, required VoidCallback onTap}) {
    return Card(
      child: ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: AppColors.primary),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle),
        trailing: const Icon(Icons.chevron_right, color: Colors.grey),
        onTap: onTap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = (_fullName == null || _fullName!.trim().isEmpty) ? 'Customer' : _fullName!.trim();

    return Scaffold(
      appBar: AppBar(title: Text(LanguageService.t('profile'))),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Center(
                  child: CircleAvatar(
                    radius: 38,
                    backgroundColor: AppColors.primaryLight,
                    child: Text(
                      name[0].toUpperCase(),
                      style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: AppColors.primary),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Center(child: Text(name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
                if (_email != null)
                  Center(child: Text(_email!, style: const TextStyle(color: AppColors.textMuted))),
                const SizedBox(height: 24),
                _tile(
                  icon: Icons.settings_outlined,
                  title: LanguageService.t('settings'),
                  subtitle: 'Account, Notifications, Language & Legal Info',
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => const CustomerSettingsScreen()));
                    _load();
                  },
                ),
                _tile(
                  icon: Icons.home_work_outlined,
                  title: 'Household Information',
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HouseholdInfoScreen())),
                ),
                _tile(
                  icon: Icons.location_on_outlined,
                  title: 'Delivery Locations',
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SavedLocationsScreen())),
                ),
                _tile(
                  icon: Icons.phone_outlined,
                  title: 'Contact Number',
                  subtitle: _phone ?? 'Add a number so your driver can reach you',
                  onTap: _editPhone,
                ),
                const SizedBox(height: 24),
                OutlinedButton.icon(
                  onPressed: () async {
                    await logoutWithConfirmation(context);
                  },
                  icon: const Icon(Icons.logout),
                  label: const Text('LOGOUT'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ],
            ),
    );
  }
}
