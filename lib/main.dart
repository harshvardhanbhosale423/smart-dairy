import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';

import 'core/constants/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_provider.dart';
import 'core/localization/app_localizations.dart';
import 'core/localization/locale_provider.dart';
import 'core/services/notification_service.dart';
import 'core/services/local_database_service.dart';
import 'core/services/network_service.dart';

import 'features/auth/providers/auth_provider.dart';
import 'features/auth/screens/login_screen.dart';
import 'features/customers/providers/customer_provider.dart';
import 'features/milk_entry/providers/milk_entry_provider.dart';
import 'features/ledger/providers/ledger_provider.dart';
import 'features/billing/providers/billing_provider.dart';
import 'features/payments/providers/payment_provider.dart';
import 'features/expenses/providers/expense_provider.dart';
import 'features/reports/providers/report_provider.dart';
import 'features/owner_dashboard/providers/dashboard_provider.dart';
import 'features/owner_dashboard/screens/owner_main_nav_screen.dart';
import 'features/customer_dashboard/screens/customer_main_nav_screen.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize offline-first persistent local database
  try {
    await LocalDatabaseService().init();
  } catch (e) {
    debugPrint('Local DB init note: $e');
  }

  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    await NotificationService.initialize();
  } catch (e) {
    debugPrint('Firebase init note: $e');
  }

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => LocaleProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => CustomerProvider()),
        ChangeNotifierProvider(create: (_) => MilkEntryProvider()),
        ChangeNotifierProvider(create: (_) => LedgerProvider()),
        ChangeNotifierProvider(create: (_) => BillingProvider()),
        ChangeNotifierProvider(create: (_) => PaymentProvider()),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => ReportProvider()),
        ChangeNotifierProvider(create: (_) => DashboardProvider()),
      ],
      child: const SmartDairyApp(),
    ),
  );
}

class SmartDairyApp extends StatelessWidget {
  const SmartDairyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final localeProvider = context.watch<LocaleProvider>();
    final themeProvider = context.watch<ThemeProvider>();

    return MaterialApp(
      title: 'Smart Dairy',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeProvider.themeMode,
      locale: localeProvider.locale,
      supportedLocales: const [
        Locale('mr', 'IN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const OnlineGate(child: AuthGate()),
    );
  }
}

class OnlineGate extends StatefulWidget {
  final Widget child;
  const OnlineGate({super.key, required this.child});

  @override
  State<OnlineGate> createState() => _OnlineGateState();
}

class _OnlineGateState extends State<OnlineGate> with WidgetsBindingObserver {
  bool _isChecking = true;
  bool _isOnline = true;
  bool _wasEverOnline = false;
  Timer? _periodicTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkConnectivity(initial: true);
    _periodicTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      _checkConnectivity();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _periodicTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkConnectivity();
    }
  }

  Future<void> _checkConnectivity({bool initial = false}) async {
    if (initial && mounted) setState(() => _isChecking = true);
    final online = await NetworkService.hasInternet();
    if (!mounted) return;
    final cameOnlineFromOffline = online && !_isOnline;
    setState(() {
      _isOnline = online;
      if (online) _wasEverOnline = true;
      _isChecking = false;
    });
    if (cameOnlineFromOffline) {
      final auth = context.read<AuthProvider>();
      if (auth.currentUser == null && auth.status != AuthStatus.authenticating) {
        auth.restoreSession();
      }
    }
  }

  Widget _buildOfflineScreen() {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: AppColors.error.withOpacity(0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.wifi_off_rounded, size: 64, color: AppColors.error),
                ),
                const SizedBox(height: 20),
                const Text(
                  'इंटरनेट कनेक्शन बंद आहे!',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: AppColors.error),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 10),
                const Text(
                  'सर्व डेटा अचूक सिंक होण्यासाठी Smart Dairy ॲप फक्त ऑनलाईन चालते.\nकृपया मोबाईल डेटा किंवा Wi-Fi चालू करा.',
                  style: TextStyle(fontSize: 14, color: AppColors.textMuted, height: 1.5),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 28),
                ElevatedButton.icon(
                  onPressed: () => _checkConnectivity(initial: true),
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('पुन्हा तपासा (Retry)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.darkGreen,
                    foregroundColor: AppColors.pureWhite,
                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isChecking && !_wasEverOnline) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: AppColors.darkGreen),
              SizedBox(height: 16),
              Text(
                'सर्व्हरशी जोडत आहे...\nConnecting to Smart Dairy Cloud...',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AppColors.textMuted),
              ),
            ],
          ),
        ),
      );
    }

    if (!_wasEverOnline && !_isOnline) {
      return _buildOfflineScreen();
    }

    return Stack(
      children: [
        widget.child,
        if (!_isOnline) Positioned.fill(child: _buildOfflineScreen()),
      ],
    );
  }
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();

    if (auth.status == AuthStatus.authenticating && auth.currentUser == null) {
      return const Scaffold(
        body: Center(
          child: CircularProgressIndicator(),
        ),
      );
    }

    final user = auth.currentUser;
    if (user != null) {
      if (user.isOwner) {
        return const OwnerMainNavScreen();
      } else {
        return const CustomerMainNavScreen();
      }
    }

    return const LoginScreen();
  }
}

