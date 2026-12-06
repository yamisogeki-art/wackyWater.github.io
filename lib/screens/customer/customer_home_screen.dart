import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/order_estimate_service.dart';
import '../../widgets/announcement_banner.dart';
import '../../theme/app_colors.dart';
import '../../utils/format.dart';
import '../../widgets/wave_header.dart';
import '../../widgets/reminder_notification_card.dart';
import 'customer_profile_screen.dart';
import 'household_info_screen.dart';
import 'next_order_estimate_screen.dart';
import 'order_history_screen.dart';
import 'order_water_screen.dart';
import 'saved_locations_screen.dart';

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});

  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> {
  int _selectedIndex = 0;
  Map<String, dynamic>? _userProfile;
  bool _isLoadingProfile = true;

  @override
  void initState() {
    super.initState();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        final response = await Supabase.instance.client
            .from('profiles')
            .select('full_name')
            .eq('id', user.id)
            .single();
        if (mounted) setState(() => _userProfile = response);
      }
    } catch (e) {
      debugPrint('Error loading profile: $e');
    } finally {
      if (mounted) setState(() => _isLoadingProfile = false);
    }
  }

  void _onItemTapped(int index) {
    setState(() => _selectedIndex = index);
    if (index == 0) _loadProfile(); // name may have changed in Settings
  }

  @override
  Widget build(BuildContext context) {
    // Bottom navigation follows the mockup: Home, Order, History, Profile.
    // IndexedStack keeps each tab alive, so switching tabs does not reload it.
    final List<Widget> pages = [
      HomeDashboard(
        userName: _userProfile?['full_name'],
        isLoading: _isLoadingProfile,
        onProfileChanged: _loadProfile,
      ),
      const OrderWaterScreen(),
      const OrderHistoryScreen(),
      const CustomerProfileScreen(),
    ];

    return Scaffold(
      body: IndexedStack(index: _selectedIndex, children: pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: _onItemTapped,
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.home_outlined), activeIcon: Icon(Icons.home), label: 'Home'),
          BottomNavigationBarItem(icon: Icon(Icons.water_drop_outlined), activeIcon: Icon(Icons.water_drop), label: 'Order'),
          BottomNavigationBarItem(icon: Icon(Icons.history), label: 'History'),
          BottomNavigationBarItem(icon: Icon(Icons.person_outline), activeIcon: Icon(Icons.person), label: 'Profile'),
        ],
      ),
    );
  }
}

class HomeDashboard extends StatefulWidget {
  final String? userName;
  final bool isLoading;
  final VoidCallback? onProfileChanged;
  const HomeDashboard({super.key, this.userName, this.isLoading = false, this.onProfileChanged});

  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard> {
  late Future<OrderEstimate?> _estimateFuture = OrderEstimateService.compute();
  late final Stream<List<Map<String, dynamic>>> _ordersStream = _openOrders();

  static const _openStatuses = ['pending', 'assigned', 'in_transit'];

  Stream<List<Map<String, dynamic>>> _openOrders() {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) return Stream.value(const []);
    return Supabase.instance.client
        .from('delivery_requests')
        .stream(primaryKey: ['id'])
        .eq('customer_id', uid)
        .order('requested_at', ascending: false)
        .map((rows) => rows.where((r) => _openStatuses.contains(r['status'])).toList());
  }

  /// Opens a page, then refreshes the reminder (household info may have changed).
  Future<void> _open(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (!mounted) return;
    setState(() => _estimateFuture = OrderEstimateService.compute());
    widget.onProfileChanged?.call();
  }

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 18) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.isLoading ? 'Loading...' : (widget.userName ?? 'Customer');
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        body: RefreshIndicator(
          onRefresh: () async {
            setState(() => _estimateFuture = OrderEstimateService.compute());
            widget.onProfileChanged?.call();
          },
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              WaveHeader(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 64),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(Icons.water_drop_outlined),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_greeting, style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.85))),
                          Text(name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: Colors.white)),
                          Text('Wacky Water · Pure water, delivered',
                              style: TextStyle(fontSize: 12, color: Colors.white.withValues(alpha: 0.8))),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Transform.translate(
                offset: const Offset(0, -40),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      StreamBuilder<List<Map<String, dynamic>>>(
                        stream: _ordersStream,
                        builder: (context, snap) {
                          final open = snap.data ?? const [];
                          if (open.isEmpty) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 14),
                            child: _ActiveOrderCard(order: open.first, more: open.length - 1),
                          );
                        },
                      ),
                      _OrderButton(onTap: () => _open(const OrderWaterScreen())),
                      FutureBuilder<OrderEstimate?>(
                        future: _estimateFuture,
                        builder: (context, snapshot) {
                          final estimate = snapshot.data;
                          // Only nudge when the next order is within 3 days (or overdue).
                          if (estimate == null || estimate.daysUntil > 3) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(top: 14),
                            child: ReminderNotificationCard(
                              gallons: estimate.gallons,
                              daysUntil: estimate.daysUntil,
                              onTap: () => _open(const OrderWaterScreen()),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 14),
                      const AnnouncementBanner(),
                      const SizedBox(height: 8),
                      const SectionLabel('Manage'),
                      const SizedBox(height: 10),
                      _buildActionCard(
                        title: 'Delivery Locations',
                        subtitle: 'Manage your saved addresses',
                        icon: Icons.location_on_outlined,
                        onTap: () => _open(const SavedLocationsScreen()),
                      ),
                      const SizedBox(height: 10),
                      _buildActionCard(
                        title: 'Household Info',
                        subtitle: 'Helps estimate when you need water',
                        icon: Icons.home_work_outlined,
                        onTap: () => _open(const HouseholdInfoScreen()),
                      ),
                      const SizedBox(height: 10),
                      _buildActionCard(
                        title: 'Next Order Estimate',
                        subtitle: 'Based on your usual schedule',
                        icon: Icons.event_outlined,
                        onTap: () => _open(const NextOrderEstimateScreen()),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.borderSoft),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: AppColors.mist, borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, color: AppColors.primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    Text(subtitle, style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Big blue "Order water" button card.
class _OrderButton extends StatelessWidget {
  final VoidCallback onTap;
  const _OrderButton({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.28), blurRadius: 20, offset: const Offset(0, 8))],
      ),
      child: Material(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.water_drop, color: Colors.white),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Order water', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white)),
                      Text('Refill or new gallon, delivered to you',
                          style: TextStyle(fontSize: 13, color: Color(0xDDFFFFFF))),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Card for the customer's newest open order with a 4-step progress bar.
class _ActiveOrderCard extends StatelessWidget {
  final Map<String, dynamic> order;
  final int more;
  const _ActiveOrderCard({required this.order, required this.more});

  @override
  Widget build(BuildContext context) {
    final status = '${order['status']}';
    final step = switch (status) { 'assigned' => 2, 'in_transit' => 3, _ => 1 };
    final title = switch (status) {
      'assigned' => 'Driver assigned',
      'in_transit' => 'On the way',
      _ => 'Waiting for a driver',
    };
    final gallons = (order['gallons_requested'] as num?)?.toInt() ?? 0;
    final total = (order['total_amount'] as num?)?.toDouble();
    final details = [
      gallonsLabel(gallons),
      if (total != null) money(total),
      if (more > 0) '+$more more',
    ].join(' · ');

    Widget bar(int i) => Expanded(
      child: Container(
        height: 6,
        margin: EdgeInsets.only(right: i < 4 ? 6 : 0),
        decoration: BoxDecoration(
          color: i < step ? AppColors.primary : (i == step ? AppColors.aquaBlue : const Color(0xFFE2E8F0)),
          borderRadius: BorderRadius.circular(6),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: AppColors.softShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SectionLabel('Your order'),
                    const SizedBox(height: 4),
                    Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    Text(details, style: const TextStyle(fontSize: 13, color: AppColors.textMuted)),
                  ],
                ),
              ),
              StatusChip(status),
            ],
          ),
          const SizedBox(height: 14),
          Row(children: [for (var i = 1; i <= 4; i++) bar(i)]),
          const SizedBox(height: 6),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Placed', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
              Text('Assigned', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
              Text('In transit', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
              Text('Delivered', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.textMuted)),
            ],
          ),
        ],
      ),
    );
  }
}
