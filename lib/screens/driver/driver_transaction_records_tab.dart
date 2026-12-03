import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/watery_button.dart';
import 'transaction_record_screen.dart';

/// Driver Unified Sales Records View combining assigned deliveries and added walk-in records
/// into one ready-to-submit daily record batch.
class DriverTransactionRecordsTab extends StatefulWidget {
  const DriverTransactionRecordsTab({super.key});

  @override
  State<DriverTransactionRecordsTab> createState() => _DriverTransactionRecordsTabState();
}

class _DriverTransactionRecordsTabState extends State<DriverTransactionRecordsTab> {
  late final Stream<List<Map<String, dynamic>>> _transactionsStream;
  bool _isSubmittingBatch = false;

  @override
  void initState() {
    super.initState();
    final driverId = Supabase.instance.client.auth.currentUser?.id;
    _transactionsStream = driverId == null
        ? Stream.value(<Map<String, dynamic>>[])
        : Supabase.instance.client
            .from('customer_transactions')
            .stream(primaryKey: ['id'])
            .eq('driver_id', driverId)
            .order('created_at', ascending: false);
  }

  String _todayStr() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  Future<void> _submitDailyBatch(List<Map<String, dynamic>> todayRecords, double totalGal, double totalCash) async {
    if (todayRecords.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No sales records to submit for today.')),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Submit Daily Delivery Batch?', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Submit all today\'s assigned deliveries and walk-in sales records as one combined batch report to the admin?',
              style: TextStyle(fontSize: 13, color: Color(0xFF334155)),
            ),
            const SizedBox(height: 14),
            _batchSummaryRow('Total Records:', '${todayRecords.length} Sales'),
            _batchSummaryRow('Total Volume:', '${totalGal % 1 == 0 ? totalGal.toInt() : totalGal.toStringAsFixed(1)} Gallons'),
            _batchSummaryRow('Total Cash Collected:', '₱${totalCash.toStringAsFixed(2)}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.black54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF16A34A),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Confirm & Submit Batch', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _isSubmittingBatch = true);

    try {
      // Sync daily aggregate volume to daily_transactions
      await Supabase.instance.client.rpc('upsert_daily_gallons', params: {
        'p_date': _todayStr(),
        'p_gallons': totalGal,
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            backgroundColor: Color(0xFF10B981),
            content: Text('✅ Today\'s daily delivery record batch submitted successfully to admin.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to submit batch: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmittingBatch = false);
    }
  }

  Future<void> _editRecord(Map<String, dynamic> tx) async {
    final gallonsC = TextEditingController(text: (tx['gallons'] as num?)?.toString() ?? '1');
    final nameC = TextEditingController(text: (tx['customer_name'] as String?) ?? '');

    final edited = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Edit Transaction Record', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameC,
              decoration: const InputDecoration(labelText: 'Customer Name', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: gallonsC,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Quantity (Gallons)', border: OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Save Edits', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (edited == true && mounted) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Confirm Changes'),
          content: const Text('Are you sure you want to save changes to this record?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0284C7), foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Confirm', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );

      if (confirmed == true) {
        final gal = double.tryParse(gallonsC.text.trim()) ?? (tx['gallons'] as num).toDouble();
        final unitPrice = (tx['price_per_gallon'] as num?)?.toDouble() ?? 20.0;
        final newTotal = gal * (unitPrice + 5.0);

        await Supabase.instance.client.from('customer_transactions').update({
          'customer_name': nameC.text.trim(),
          'gallons': gal,
          'total_amount': newTotal,
          'amount_paid': newTotal,
        }).eq('id', tx['id']);

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(backgroundColor: Color(0xFF10B981), content: Text('Record updated successfully.')),
          );
        }
      }
    }
    gallonsC.dispose();
    nameC.dispose();
  }

  Future<void> _deleteRecord(Map<String, dynamic> tx) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete Sales Record?'),
        content: const Text('Are you sure you want to delete this record? This action cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await Supabase.instance.client.from('customer_transactions').delete().eq('id', tx['id']);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(backgroundColor: Colors.red, content: Text('Record deleted.')),
        );
      }
    }
  }

  Widget _batchSummaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(fontSize: 13, color: Color(0xFF64748B))),
          Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF0F172A))),
        ],
      ),
    );
  }

  Widget _summaryStatCard({
    required String title,
    required String value,
    required IconData icon,
    required Color color,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            value,
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: color),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Sales records'),
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: _transactionsStream,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final rawTransactions = snapshot.data ?? [];
          final todayStr = _todayStr();
          final todayRecords = rawTransactions.where((t) => t['transaction_date'] == todayStr).toList();

          double totalGallons = 0;
          double totalMoney = 0;
          double totalCOD = 0;

          for (final tx in rawTransactions) {
            final gal = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
            final price = (tx['price_per_gallon'] as num?)?.toDouble() ?? 20.0;
            final paid = (tx['amount_paid'] as num?)?.toDouble() ?? (gal * price);

            totalGallons += gal;
            totalMoney += paid;
            totalCOD += paid;
          }

          double todayGal = 0;
          double todayCash = 0;
          for (final tx in todayRecords) {
            final gal = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
            final price = (tx['price_per_gallon'] as num?)?.toDouble() ?? 20.0;
            final paid = (tx['amount_paid'] as num?)?.toDouble() ?? (gal * price);
            todayGal += gal;
            todayCash += paid;
          }

          return Column(
            children: [
              // SUMMARY HEADER
              Container(
                padding: const EdgeInsets.all(16),
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'UNIFIED DELIVERY & COLLECTION SUMMARY',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFF64748B), letterSpacing: 0.5),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _summaryStatCard(
                            title: 'Delivered Gallons',
                            value: '${totalGallons % 1 == 0 ? totalGallons.toInt() : totalGallons.toStringAsFixed(1)} Gal',
                            icon: Icons.water_drop_outlined,
                            color: const Color(0xFF0284C7),
                            bgColor: const Color(0xFFF0F9FF),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _summaryStatCard(
                            title: 'Total Collection',
                            value: '₱${totalMoney.toStringAsFixed(2)}',
                            icon: Icons.monetization_on_outlined,
                            color: const Color(0xFF16A34A),
                            bgColor: const Color(0xFFF0FDF4),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _summaryStatCard(
                            title: 'Cash Total',
                            value: '₱${totalCOD.toStringAsFixed(2)}',
                            icon: Icons.payments_outlined,
                            color: const Color(0xFFD97706),
                            bgColor: const Color(0xFFFFFBEB),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _summaryStatCard(
                            title: 'Sales Recorded',
                            value: '${rawTransactions.length}',
                            icon: Icons.receipt_long_outlined,
                            color: const Color(0xFF2563EB),
                            bgColor: const Color(0xFFEFF6FF),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Ready-To-Submit Batch Action Button
                    WateryButton(
                      label: _isSubmittingBatch ? 'SUBMITTING...' : 'Submit Record (${todayRecords.length})',
                      icon: Icons.send_rounded,
                      startColor: const Color(0xFF16A34A),
                      endColor: const Color(0xFF15803D),
                      onPressed: (_isSubmittingBatch || todayRecords.isEmpty)
                          ? null
                          : () => _submitDailyBatch(todayRecords, todayGal, todayCash),
                    ),
                  ],
                ),
              ),

              // TRANSACTIONS LIST
              Expanded(
                child: rawTransactions.isEmpty
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.receipt_long_outlined, size: 48, color: Color(0xFF94A3B8)),
                            SizedBox(height: 12),
                            Text(
                              'No transactions recorded yet.',
                              style: TextStyle(color: Color(0xFF64748B), fontSize: 14, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: rawTransactions.length,
                        itemBuilder: (context, index) {
                          final tx = rawTransactions[index];
                          final gal = (tx['gallons'] as num?)?.toDouble() ?? 0.0;
                          final price = (tx['price_per_gallon'] as num?)?.toDouble() ?? 20.0;
                          final total = (tx['total_amount'] as num?)?.toDouble() ?? (gal * price);
                          final status = (tx['status'] ?? 'paid').toString();
                          final isPaid = status == 'paid';
                          final dateRaw = tx['transaction_date'] ?? tx['created_at'];
                          DateTime dateVal = DateTime.now();
                          if (dateRaw != null) {
                            dateVal = DateTime.tryParse(dateRaw.toString()) ?? DateTime.now();
                          }

                          final sourceType = tx['source_type']?.toString() ??
                              (tx['delivery_request_id'] != null ? 'assigned_delivery' : 'walk_in');
                          final isAssigned = sourceType == 'assigned_delivery';

                          const paymentMethod = 'Cash on Delivery (COD)';

                          return Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0xFFCBD5E1), width: 1.2),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x0A000000),
                                  blurRadius: 6,
                                  offset: Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Expanded(
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              tx['customer_name'] ?? tx['customer_id']?.toString().substring(0, 8) ?? 'Customer',
                                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Color(0xFF111827)),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: isAssigned ? const Color(0xFFE0F2FE) : const Color(0xFFFEF3C7),
                                              borderRadius: BorderRadius.circular(4),
                                              border: Border.all(color: isAssigned ? const Color(0xFF0284C7) : const Color(0xFFD97706)),
                                            ),
                                            child: Text(
                                              isAssigned ? 'App Delivery' : 'Walk-In Record',
                                              style: TextStyle(
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w800,
                                                color: isAssigned ? const Color(0xFF0369A1) : const Color(0xFF92400E),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '₱${total.toStringAsFixed(2)}',
                                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16.5, color: Color(0xFF111827)),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),

                                Row(
                                  children: [
                                    const Icon(Icons.location_on, size: 15, color: Color(0xFF0284C7)),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        tx['location'] ?? tx['address_line'] ?? tx['area'] ?? 'Tungawan, Zamboanga Sibugay',
                                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Color(0xFF1E293B)),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),

                                Text(
                                  'Quantity: ${gal % 1 == 0 ? gal.toInt() : gal.toStringAsFixed(1)} Gal (${tx['water_type'] == 'mineral' ? 'Mineral' : 'Purified Water'})',
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFF111827)),
                                ),
                                const SizedBox(height: 10),
                                const Divider(height: 1, color: Color(0xFFE2E8F0)),
                                const SizedBox(height: 10),

                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: isPaid ? const Color(0xFFDCFCE7) : const Color(0xFFFEF3C7),
                                            borderRadius: BorderRadius.circular(6),
                                            border: Border.all(color: isPaid ? const Color(0xFF16A34A) : const Color(0xFFD97706)),
                                          ),
                                          child: Text(
                                            isPaid ? 'Paid' : 'Credit',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w900,
                                              color: isPaid ? const Color(0xFF14532D) : const Color(0xFF78350F),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        const Text(
                                          paymentMethod,
                                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF334155)),
                                        ),
                                      ],
                                    ),
                                    Row(
                                      children: [
                                        IconButton(
                                          icon: const Icon(Icons.edit_outlined, size: 18, color: Color(0xFF0284C7)),
                                          onPressed: () => _editRecord(tx),
                                          tooltip: 'Edit record',
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
                                          onPressed: () => _deleteRecord(tx),
                                          tooltip: 'Delete record',
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                Text(
                                  '${formatLongDate(dateVal)} - ${formatTime12(dateVal)}',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF334155)),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_shopping_cart),
        label: const Text('Add Record', style: TextStyle(fontWeight: FontWeight.bold)),
        onPressed: () {
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const TransactionRecordScreen()),
          );
        },
      ),
    );
  }
}
