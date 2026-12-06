import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../services/driver_location_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/validators.dart';
import '../../widgets/logout_confirm.dart';

class DriverProfileTab extends StatefulWidget {
  const DriverProfileTab({super.key});

  @override
  State<DriverProfileTab> createState() => _DriverProfileTabState();
}

class _DriverProfileTabState extends State<DriverProfileTab> {
  final _locationService = DriverLocationService.instance;
  String? _fullName;
  String? _phone;
  String? _vehicle;
  int _completedCount = 0;
  int _canceledCount = 0;
  bool _isLoading = true;

  String? get _email => Supabase.instance.client.auth.currentUser?.email;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      setState(() => _isLoading = false);
      return;
    }

    try {
      final row = await Supabase.instance.client
          .from('profiles')
          .select('full_name, phone, vehicle')
          .eq('id', user.id)
          .maybeSingle();

      final requests = await Supabase.instance.client
          .from('delivery_requests')
          .select('status')
          .eq('driver_id', user.id);

      int completed = 0;
      int canceled = 0;
      for (final item in requests as List) {
        final r = Map<String, dynamic>.from(item as Map);
        final st = (r['status'] as String? ?? '').toLowerCase();
        if (st == 'delivered') {
          completed++;
        } else if (st == 'cancelled') {
          canceled++;
        }
      }

      if (mounted) {
        setState(() {
          _fullName = row?['full_name'] as String?;
          _phone = row?['phone'] as String?;
          _vehicle = row?['vehicle'] as String?;
          _completedCount = completed;
          _canceledCount = canceled;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _toggleOnline(bool value) async {
    if (value) {
      final ok = await _locationService.start();
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Location permission is required to go online.')),
        );
      }
    } else {
      await _locationService.stop();
    }
  }

  Future<void> _editPhone() async {
    final phoneC = TextEditingController(text: _phone ?? '');
    final newPhone = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Update Contact Phone'),
        content: TextField(
          controller: phoneC,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(
            labelText: 'Phone Number',
            hintText: 'e.g. 09171234567',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, null),
            child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, phoneC.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    phoneC.dispose();

    if (newPhone == null || !mounted) return;
    final phoneErr = InputValidators.optionalPhone(newPhone);
    if (phoneErr != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(phoneErr)));
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Are you sure you want to proceed?'),
        content: Text('Save new phone number "${newPhone.isEmpty ? 'None' : newPhone}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      try {
        await Supabase.instance.client.rpc('update_my_profile', params: {'p_phone': newPhone});
        await _loadProfile();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(backgroundColor: Color(0xFF10B981), content: Text('Phone number updated successfully.')),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to update phone: ${friendlyError(e)}')),
          );
        }
      }
    }
  }

  Future<void> _deletePhone() async {
    if (_phone == null || _phone!.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Are you sure you want to proceed?'),
        content: const Text('Delete your contact phone number?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete Phone'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        try {
          await Supabase.instance.client.rpc('update_my_profile', params: {'p_phone': ''});
          await _loadProfile();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(backgroundColor: Colors.red, content: Text('Phone number removed.')),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Failed to remove phone: ${friendlyError(e)}')),
            );
          }
        }
      }
    }
  }

  Future<void> _logout() async {
    if (!await confirmLogout(context)) return;
    await _locationService.stop();
    await Supabase.instance.client.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    final driverName = (_fullName != null && _fullName!.trim().isNotEmpty)
        ? _fullName!
        : (_email != null ? _email!.split('@').first : 'Driver');

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Driver Profile'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const SizedBox(height: 10),
            CircleAvatar(
              radius: 40,
              backgroundColor: const Color(0xFF0284C7),
              child: Text(
                driverName[0].toUpperCase(),
                style: const TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: Colors.white),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              driverName,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
            ),
            if (_email != null) ...[
              const SizedBox(height: 2),
              Text(_email!, style: const TextStyle(color: Color(0xFF64748B), fontSize: 13)),
            ],
            const SizedBox(height: 16),

            // Delivery Status Summary
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '$_completedCount',
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Color(0xFF16A34A)),
                        ),
                        const SizedBox(height: 2),
                        const Text('Completed', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                      ],
                    ),
                  ),
                  const SizedBox(height: 36, child: VerticalDivider(width: 1, color: Color(0xFFE2E8F0))),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '$_canceledCount',
                          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Colors.red),
                        ),
                        const SizedBox(height: 2),
                        const Text('Canceled', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Online status toggle card
            ValueListenableBuilder<bool>(
              valueListenable: DriverLocationService.driverOnlineState,
              builder: (context, isOnline, _) {
                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: isOnline ? const Color(0xFFDCFCE7) : const Color(0xFFF1F5F9),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.my_location,
                              color: isOnline ? const Color(0xFF16A34A) : Colors.grey,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isOnline ? 'Online & Location Active' : 'Offline',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                              ),
                              const Text(
                                'Share live position with dispatch',
                                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                              ),
                            ],
                          ),
                        ],
                      ),
                      Switch(
                        value: isOnline,
                        activeTrackColor: const Color(0xFF16A34A),
                        onChanged: _toggleOnline,
                      ),
                    ],
                  ),
                );
              },
            ),

            const SizedBox(height: 16),

            // Vehicle Info Card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.local_shipping_outlined, color: AppColors.primary, size: 24),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Assigned Vehicle', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                        const SizedBox(height: 2),
                        Text(_vehicle ?? 'L300 Water Truck',
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Phone number card with Edit & Delete options
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.phone_outlined, color: AppColors.primary, size: 24),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Contact Phone', style: TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                        const SizedBox(height: 2),
                        Text(
                          _phone ?? 'No phone set',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit Phone',
                    icon: const Icon(Icons.edit_outlined, color: AppColors.primary),
                    onPressed: _editPhone,
                  ),
                  if (_phone != null && _phone!.isNotEmpty)
                    IconButton(
                      tooltip: 'Delete Phone',
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: _deletePhone,
                    ),
                ],
              ),
            ),

            const SizedBox(height: 28),

            // Sign Out Button
            SizedBox(
              width: double.infinity,
              height: 50,
              child: OutlinedButton.icon(
                onPressed: _logout,
                icon: const Icon(Icons.logout, color: Colors.red),
                label: const Text('LOGOUT', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.red)),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: Colors.red),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}