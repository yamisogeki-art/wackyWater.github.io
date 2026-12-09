import 'dart:async';

import 'package:flutter/material.dart';
import 'services/admin_notification_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'screens/auth/login_screen.dart';
import 'screens/auth/set_new_password_screen.dart';
import 'screens/role_router.dart';
import 'services/delivery_fee_service.dart';
import 'services/driver_location_service.dart';
import 'services/driver_notification_service.dart';
import 'services/customer_notification_service.dart';
import 'services/language_service.dart';
import 'services/walk_in_outbox.dart';
import 'theme/app_theme.dart';

// Supabase project credentials. The anon key is public by design; the data is
// protected by Row Level Security and the guards in supabase/01_wackysmart_update.sql.
// Never put the service_role key in the app.
const String supabaseUrl = 'https://hsrsuuyqqtyqeutcvorp.supabase.co';
const String supabaseAnonKey =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImhzcnN1dXlxcXR5cWV1dGN2b3JwIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODgwODQ4NzcsImV4cCI6MjEwMzY2MDg3N30.4S81Zzktm9RTD_HvqWT8LXXdBrtK4Znt3sa60uvLGYc';

/// Lets non-widget code (like the sign-out listener) reach the navigator.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: supabaseUrl,
    publishableKey: supabaseAnonKey,
    authOptions: const FlutterAuthClientOptions(authFlowType: AuthFlowType.pkce),
  );
  await LanguageService.init();
  // Switching language in Settings redraws every open screen in the new language.
  LanguageService.currentLanguage.addListener(_redrawAll);
  AdminNotificationService.instance.navigatorKey = appNavigatorKey;
  DriverNotificationService.instance.navigatorKey = appNavigatorKey;
  DeliveryFeeService.fetchRates(); // warm the price cache; screens refresh it too

  runApp(const WackySmartApp());
}

void _redrawAll() {
  void mark(Element e) {
    e.markNeedsBuild();
    e.visitChildren(mark);
  }

  WidgetsBinding.instance.rootElement?.visitChildren(mark);
}

class WackySmartApp extends StatelessWidget {
  const WackySmartApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppFontSize>(
      valueListenable: LanguageService.currentFontSize,
      builder: (context, _, __) => MaterialApp(
        title: 'Wacky Water',
        debugShowCheckedModeBanner: false,
        navigatorKey: appNavigatorKey,
        theme: AppTheme.customerTheme,
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(LanguageService.textScale)),
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: const AuthGate(),
      ),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  StreamSubscription<AuthState>? _sub;
  bool _recoveringPassword = false;

  @override
  void initState() {
    super.initState();
    _sub = Supabase.instance.client.auth.onAuthStateChange.listen((data) async {
      switch (data.event) {
        case AuthChangeEvent.signedOut:
          // Close every screen opened on top of the home screen, so nothing
          // keeps running (or showing data) after logout.
          await DriverLocationService.instance.stop();
          await AdminNotificationService.instance.stop();
          await DriverNotificationService.instance.stop();
          await CustomerNotificationService.instance.stop();
          await WalkInOutbox.instance.stop(); // unsent sales stay on the phone for that driver
          appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
          _recoveringPassword = false;
          break;
        case AuthChangeEvent.passwordRecovery:
          // The reset link signs the user in; ask for the new password first.
          _recoveringPassword = true;
          break;
        default:
          break;
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = Supabase.instance.client.auth.currentSession;
    if (session == null) return const LoginScreen();
    if (_recoveringPassword) {
      return SetNewPasswordScreen(onDone: () => setState(() => _recoveringPassword = false));
    }
    // Keyed by user id so switching accounts always reloads the role.
    return RoleRouter(key: ValueKey(session.user.id));
  }
}
