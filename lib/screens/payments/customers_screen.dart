import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'date_range_filter_bar.dart';
import 'schema_config.dart';

// ---- adjust to your schema ---------------------------------------------------
// (customers table / name column live in schema_config.dart)
const String kCustomerPhoneCol = 'phone';
const String kCustomerDateCol = 'created_at'; // the date the filter applies to (registered date)
// -----------------------------------------------------------------------------

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  DateTimeRange? _range;
  String _search = '';
  late Future<List<Map<String, dynamic>>> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var q = Supabase.instance.client
        .from(kCustomersTable)
        .select('id, $kCustomerNameCol, $kCustomerPhoneCol, $kCustomerDateCol')
        .eq(kCustomerRoleCol, kCustomerRoleValue);
    if (_range != null) {
      q = q.gte(kCustomerDateCol, rangeStartUtc(_range!)).lt(kCustomerDateCol, rangeEndExclusiveUtc(_range!));
    }
    final rows = await q.order(kCustomerDateCol, ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _reload() => setState(() => _future = _load());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Customers')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  decoration: InputDecoration(
                    hintText: 'Search name or phone',
                    prefixIcon: const Icon(Icons.search),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => _search = v.trim().toLowerCase()),
                ),
                const SizedBox(height: 10),
                DateRangeFilterBar(
                  range: _range,
                  onChanged: (r) {
                    _range = r;
                    _reload();
                  },
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                _reload();
                await _future;
              },
              child: FutureBuilder<List<Map<String, dynamic>>>(
                future: _future,
                builder: (context, snap) {
                  if (snap.connectionState == ConnectionState.waiting) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snap.hasError) {
                    return ListView(children: [
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text('Could not load customers: ${snap.error}',
                            style: TextStyle(color: Colors.red.shade700)),
                      ),
                    ]);
                  }
                  final all = snap.data ?? [];
                  final rows = all.where((r) {
                    if (_search.isEmpty) return true;
                    final name = (r[kCustomerNameCol] ?? '').toString().toLowerCase();
                    final phone = (r[kCustomerPhoneCol] ?? '').toString().toLowerCase();
                    return name.contains(_search) || phone.contains(_search);
                  }).toList();

                  return ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: rows.length + 1,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: Text(
                            _range == null
                                ? '${rows.length} customers'
                                : '${rows.length} customers · ${DateRangeFilterBar.fmt(_range!.start)}'
                                    ' – ${DateRangeFilterBar.fmt(_range!.end)}',
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        );
                      }
                      final r = rows[i - 1];
                      final joined = DateTime.tryParse('${r[kCustomerDateCol]}')?.toLocal();
                      return ListTile(
                        title: Text('${r[kCustomerNameCol] ?? 'Unnamed'}'),
                        subtitle: Text([
                          if ((r[kCustomerPhoneCol] ?? '').toString().isNotEmpty) '${r[kCustomerPhoneCol]}',
                          if (joined != null) 'Joined ${DateRangeFilterBar.fmt(joined)}',
                        ].join(' · ')),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
