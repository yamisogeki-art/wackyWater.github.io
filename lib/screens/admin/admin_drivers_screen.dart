import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../theme/app_colors.dart';
import '../../utils/validators.dart';

class AdminDriversScreen extends StatefulWidget {
  const AdminDriversScreen({super.key});

  static const List<String> vehicleTypes = ['L300', 'Bunggo', 'Bitcho'];

  @override
  State<AdminDriversScreen> createState() => _AdminDriversScreenState();
}

class _AdminDriversScreenState extends State<AdminDriversScreen> {
  late Future<List<Map<String, dynamic>>> _drivers = _load();

  Future<List<Map<String, dynamic>>> _load() async {
    final rows = await Supabase.instance.client
        .from('profiles')
        .select('id, full_name, phone, vehicle, is_active')
        .eq('role', 'driver')
        .order('full_name');
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _drivers = _load());

  Future<void> _openCreate() async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => const _CreateDriverSheet(),
    );
    if (created == true) _reload();
  }

  Future<void> _openEdit(Map<String, dynamic> driver) async {
    final nameC = TextEditingController(text: (driver['full_name'] as String?) ?? '');
    final phoneC = TextEditingController(text: (driver['phone'] as String?) ?? '');
    String selectedVehicle = (driver['vehicle'] as String?) ?? AdminDriversScreen.vehicleTypes.first;
    if (!AdminDriversScreen.vehicleTypes.contains(selectedVehicle)) {
      selectedVehicle = AdminDriversScreen.vehicleTypes.first;
    }

    final updated = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Edit Driver Profile', style: TextStyle(fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: nameC,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Full name',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phoneC,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Phone number',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: selectedVehicle,
                  decoration: const InputDecoration(
                    labelText: 'Assigned Vehicle',
                    border: OutlineInputBorder(),
                  ),
                  items: AdminDriversScreen.vehicleTypes
                      .map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600))))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedVehicle = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () async {
                final err = InputValidators.lettersOnly(nameC.text, fieldName: 'Full name') ??
                    InputValidators.optionalPhone(phoneC.text);
                if (err != null) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(SnackBar(content: Text(err)));
                  return;
                }
                try {
                  await Supabase.instance.client.from('profiles').update({
                    'full_name': nameC.text.trim(),
                    'phone': phoneC.text.trim().isEmpty ? null : phoneC.text.trim(),
                    'vehicle': selectedVehicle,
                  }).eq('id', driver['id']);
                  if (dialogContext.mounted) Navigator.pop(dialogContext, true);
                } catch (e) {
                  if (dialogContext.mounted) {
                    ScaffoldMessenger.of(dialogContext).showSnackBar(
                      SnackBar(content: Text('Failed to update driver: ${friendlyError(e)}')),
                    );
                  }
                }
              },
              child: const Text('Save Changes', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );

    nameC.dispose();
    phoneC.dispose();

    if (updated == true) {
      _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('Driver details updated successfully.'),
          ),
        );
      }
    }
  }

  /// Drivers are deactivated, not deleted: their past deliveries and sales
  /// keep pointing at them, and a deactivated driver cannot use the app.
  Future<void> _setActive(Map<String, dynamic> driver, bool active) async {
    final driverName = (driver['full_name'] as String?)?.trim() ?? 'Driver';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(active ? 'Reactivate driver?' : 'Deactivate driver?'),
        content: Text(active
            ? '$driverName will be able to sign in and receive deliveries again.'
            : '$driverName will no longer be able to use the app. Their delivery history is kept.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: active ? AppColors.primary : Colors.red),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(active ? 'Reactivate' : 'Deactivate'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await Supabase.instance.client.from('profiles').update({'is_active': active}).eq('id', driver['id']);
      _reload();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$driverName ${active ? 'reactivated' : 'deactivated'}.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not update: ${friendlyError(e)}')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Driver Fleet Management'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: _reload,
          ),
        ],
      ),
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _drivers,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(child: Text('Could not load drivers: ${friendlyError(snapshot.error)}'));
          }
          final list = snapshot.data ?? [];
          if (list.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.directions_car_outlined, size: 56, color: Color(0xFF94A3B8)),
                    SizedBox(height: 12),
                    Text('No Drivers Registered', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                    SizedBox(height: 4),
                    Text('Tap "+ Add driver" to register your first delivery driver.', style: TextStyle(color: Color(0xFF64748B))),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: list.length,
            separatorBuilder: (context, index) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final d = list[index];
              final name = (d['full_name'] as String?)?.trim();
              final phone = (d['phone'] as String?)?.trim();
              final vehicle = (d['vehicle'] as String?) ?? 'L300';
              final active = d['is_active'] != false;
              final title = (name != null && name.isNotEmpty) ? name : 'Driver #${d['id'].toString().substring(0, 8)}';

              return Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: const [BoxShadow(color: Color(0x0A000000), blurRadius: 6, offset: Offset(0, 2))],
                ),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE0F2FE),
                    foregroundColor: Color(0xFF0284C7),
                    child: Icon(Icons.person),
                  ),
                  title: Text(active ? title : '$title (deactivated)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: active ? null : Colors.grey)),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 4.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (phone != null && phone.isNotEmpty)
                          Text('Phone: $phone', style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE0F2FE),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'Vehicle: $vehicle',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF0369A1)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Edit Driver',
                        icon: const Icon(Icons.edit_outlined, color: Color(0xFF0284C7)),
                        onPressed: () => _openEdit(d),
                      ),
                      IconButton(
                        tooltip: active ? 'Deactivate driver' : 'Reactivate driver',
                        icon: Icon(active ? Icons.person_off_outlined : Icons.person_add_alt,
                            color: active ? Colors.red : Colors.green),
                        onPressed: () => _setActive(d, !active),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.person_add),
        label: const Text('Add driver', style: TextStyle(fontWeight: FontWeight.bold)),
        onPressed: _openCreate,
      ),
    );
  }
}

class _CreateDriverSheet extends StatefulWidget {
  const _CreateDriverSheet();

  @override
  State<_CreateDriverSheet> createState() => _CreateDriverSheetState();
}

class _CreateDriverSheetState extends State<_CreateDriverSheet> {
  final _formKey = GlobalKey<FormState>();
  final _nameC = TextEditingController();
  final _emailC = TextEditingController();
  final _phoneC = TextEditingController();
  final _passC = TextEditingController();
  String _selectedVehicle = AdminDriversScreen.vehicleTypes.first;
  bool _busy = false;

  @override
  void dispose() {
    _nameC.dispose();
    _emailC.dispose();
    _phoneC.dispose();
    _passC.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _busy = true);

    try {
      final supabase = Supabase.instance.client;
      final name = _nameC.text.trim();
      final email = _emailC.text.trim().toLowerCase();
      final phone = _phoneC.text.trim().isEmpty ? null : _phoneC.text.trim();
      // The deployed create-driver function reads snake_case names
      // (it answered "email and full_name are required" to fullName).
      // Both spellings are sent so either version of the function works.
      final res = await supabase.functions.invoke(
        'create-driver',
        body: {
          'full_name': name,
          'fullName': name,
          'email': email,
          'phone': phone,
          'password': _passC.text,
          'vehicle': _selectedVehicle,
          'vehicle_type': _selectedVehicle,
        },
      );

      final status = res.status;
      final data = res.data;

      if (status != 200 || (data is Map && data['error'] != null)) {
        final err = (data is Map && data['error'] != null) ? data['error'].toString() : 'Failed to create driver (HTTP $status)';
        throw Exception(err);
      }

      // Make sure the vehicle and phone are saved even if the function
      // ignored them (admins may update profiles; see the Edit dialog).
      final newId = data is Map
          ? (data['user_id'] ?? data['id'] ?? (data['user'] is Map ? data['user']['id'] : null))
          : null;
      if (newId != null) {
        try {
          await supabase.from('profiles').update({
            'vehicle': _selectedVehicle,
            if (phone != null) 'phone': phone,
          }).eq('id', newId.toString());
        } catch (e) {
          debugPrint('create-driver: saving vehicle failed: $e');
        }
      }

      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      // FunctionException (non-200 from the function) prints as
      // "minified:...(status: 400, details: {...})" on the web; show only its message.
      var msg = friendlyError(e);
      if (e is FunctionException) {
        final d = e.details;
        msg = (d is Map && d['error'] != null)
            ? d['error'].toString()
            : 'Server answered ${e.status}${e.reasonPhrase == null || e.reasonPhrase!.isEmpty ? '' : ' ${e.reasonPhrase}'}';
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(backgroundColor: Colors.red.shade700, content: Text('Error creating driver: $msg')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, bottomInset + 20),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Add New Driver', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              TextFormField(
                controller: _nameC,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Full name', border: OutlineInputBorder()),
                validator: (v) => InputValidators.lettersOnly(v, fieldName: 'Full name'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _emailC,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
                validator: (v) => InputValidators.email(v),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phoneC,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone (optional)', border: OutlineInputBorder()),
                validator: InputValidators.optionalPhone,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedVehicle,
                decoration: const InputDecoration(
                  labelText: 'Assigned Vehicle',
                  border: OutlineInputBorder(),
                ),
                items: AdminDriversScreen.vehicleTypes
                    .map((v) => DropdownMenuItem(value: v, child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600))))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _selectedVehicle = v);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _passC,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Initial password', border: OutlineInputBorder()),
                validator: (v) => InputValidators.password(v),
              ),
              const SizedBox(height: 20),
              SizedBox(
                height: 48,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Text('Create driver account', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
