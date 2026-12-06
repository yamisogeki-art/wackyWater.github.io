import 'package:flutter/material.dart';
import '../../services/translations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/language_service.dart';
import '../../widgets/logout_confirm.dart';
import '../../theme/app_colors.dart';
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
      row = await Supabase.instance.client.from('profiles').select('full_name').eq('id', userId).maybeSingle();
    } catch (e) {
      debugPrint('Could not load profile: $e');
    }
    if (!mounted) return;
    setState(() {
      _fullName = row?['full_name'] as String?;
      _isLoading = false;
    });
  }

  Widget _tile({required IconData icon, required String title, String? subtitle, required VoidCallback onTap}) {
    return Card(
      child: ListTile(
        leading: Container(
          padding: EdgeInsets.all(8),
          decoration: BoxDecoration(color: AppColors.primaryLight, borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: AppColors.primary),
        ),
        title: Text(title, style: TextStyle(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle),
        trailing: Icon(Icons.chevron_right, color: Colors.grey),
        onTap: onTap,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final name = (_fullName == null || _fullName!.trim().isEmpty) ? tr('Customer') : _fullName!.trim();

    return Scaffold(
      appBar: AppBar(title: Text(LanguageService.t('profile'))),
      body: _isLoading
          ? Center(child: CircularProgressIndicator())
          : ListView(
              padding: EdgeInsets.all(20),
              children: [
                Center(
                  child: CircleAvatar(
                    radius: 38,
                    backgroundColor: AppColors.primaryLight,
                    child: Text(
                      name[0].toUpperCase(),
                      style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: AppColors.primary),
                    ),
                  ),
                ),
                SizedBox(height: 12),
                Center(child: Text(name, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
                if (_email != null)
                  Center(child: Text(_email!, style: TextStyle(color: AppColors.textMuted))),
                SizedBox(height: 24),
                _tile(
                  icon: Icons.settings_outlined,
                  title: LanguageService.t('settings'),
                  subtitle: tr('Account, Notifications, Language & Legal Info'),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => CustomerSettingsScreen()));
                    _load();
                  },
                ),
                _tile(
                  icon: Icons.home_work_outlined,
                  title: tr('Household Information'),
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => HouseholdInfoScreen())),
                ),
                _tile(
                  icon: Icons.location_on_outlined,
                  title: tr('Delivery Locations'),
                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SavedLocationsScreen())),
                ),
                SizedBox(height: 24),
                OutlinedButton.icon(
                  onPressed: () async {
                    await logoutWithConfirmation(context);
                  },
                  icon: Icon(Icons.logout),
                  label: Text('LOGOUT'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: BorderSide(color: Colors.red),
                    padding: EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ],
            ),
    );
  }
}
