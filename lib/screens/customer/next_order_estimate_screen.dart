import 'package:flutter/material.dart';
import '../../services/translations.dart';
import '../../services/order_estimate_service.dart';
import 'prediction_result_screen.dart';

/// Next-order estimate. A simple rule (last delivery + your usual order
/// frequency), so it is computed straight away - no model runs here.
class NextOrderEstimateScreen extends StatefulWidget {
  const NextOrderEstimateScreen({super.key});

  @override
  State<NextOrderEstimateScreen> createState() => _NextOrderEstimateScreenState();
}

class _NextOrderEstimateScreenState extends State<NextOrderEstimateScreen> {
  late final Future<OrderEstimate?> _future = OrderEstimateService.compute();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<OrderEstimate?>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Scaffold(
            appBar: AppBar(title: Text(tr('Next Order Estimate'))),
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final e = snap.data;
        return PredictionResultScreen(nextOrderDate: e?.nextOrderDate, recommendedGallons: e?.gallons);
      },
    );
  }
}
