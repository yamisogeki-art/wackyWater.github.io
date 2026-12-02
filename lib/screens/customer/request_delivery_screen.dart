import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../constants/pricing.dart';
import '../../theme/app_colors.dart';
import '../../widgets/water_ripple_scaffold.dart';
import '../../widgets/watery_button.dart';

class RequestDeliveryScreen extends StatefulWidget {
  const RequestDeliveryScreen({super.key});

  @override
  State<RequestDeliveryScreen> createState() => _RequestDeliveryScreenState();
}

class _RequestDeliveryScreenState extends State<RequestDeliveryScreen> {
  late final Stream<List<Map<String, dynamic>>> _addressesStream;
  final _gallonsController = TextEditingController(text: '5');
  String? _selectedAddressId;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    final customerId = Supabase.instance.client.auth.currentUser?.id;
    _addressesStream = customerId == null
        ? Stream.value(<Map<String, dynamic>>[])
        : Supabase.instance.client
        .from('customer_addresses')
        .stream(primaryKey: ['id'])
        .eq('customer_id', customerId)
        .order('created_at');
  }

  @override
  void dispose() {
    _gallonsController.dispose();
    super.dispose();
  }

  Future<void> _submitRequest() async {
    if (_selectedAddressId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a delivery location first.')),
      );
      return;
    }

    final gallonError = validateGallonInput(_gallonsController.text);
    if (gallonError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(gallonError)),
      );
      return;
    }

    final gallons = int.parse(_gallonsController.text.trim());

    setState(() => _isSubmitting = true);
    final customerId = Supabase.instance.client.auth.currentUser?.id;

    try {
      final parsedAddrId = int.tryParse(_selectedAddressId!) ?? _selectedAddressId!;

      await Supabase.instance.client.from('delivery_requests').insert({
        'customer_id': customerId,
        'address_id': parsedAddrId,
        'gallons_requested': gallons,
        'status': 'pending',
        'water_type': 'purified',
        'order_type': 'refill',
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('Delivery request submitted successfully!'),
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to submit delivery request: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return WaterRippleScaffold(
      appBar: AppBar(title: const Text('Request Delivery')),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _addressesStream,
        builder: (context, snapshot) {
          final addresses = snapshot.data ?? [];

          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (addresses.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Please save a delivery location first before requesting a delivery.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, color: Color(0xFF64748B)),
                ),
              ),
            );
          }

          // Pre-select first address if none chosen
          _selectedAddressId ??= addresses.first['id'].toString();

          return Padding(
            padding: const EdgeInsets.all(20.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Deliver To Location',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Color(0xFF0F172A)),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: ListView.separated(
                    itemCount: addresses.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final addr = addresses[index];
                      final id = addr['id'].toString();
                      final label = addr['label'] ?? 'Home';
                      final area = addr['area'] ?? 'Libertad, Tungawan';
                      final isSelected = _selectedAddressId == id;

                      return Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isSelected ? AppColors.primary : const Color(0xFFE2E8F0),
                            width: isSelected ? 2 : 1,
                          ),
                        ),
                        child: RadioListTile<String>(
                          value: id,
                          groupValue: _selectedAddressId,
                          activeColor: AppColors.primary,
                          title: Text(label, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                          subtitle: Text(area, style: const TextStyle(fontSize: 12.5, color: Color(0xFF64748B))),
                          onChanged: (v) => setState(() => _selectedAddressId = v),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _gallonsController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Gallons Requested',
                    hintText: 'e.g. 5',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
                const SizedBox(height: 20),
                WateryButton(
                  label: _isSubmitting ? 'SUBMITTING...' : 'SUBMIT DELIVERY REQUEST',
                  icon: Icons.send_rounded,
                  onPressed: _isSubmitting ? null : _submitRequest,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}