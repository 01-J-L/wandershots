import 'package:flutter/material.dart';

import 'api/api_client.dart';
import 'notifications/alerts.dart';
import 'screens/booking_detail_screen.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';

/// Lets a tapped notification open the booking it is about.
final navigatorKey = GlobalKey<NavigatorState>();

void _openBooking(int id) {
  if (!api.isLoggedIn) return;
  navigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => BookingDetailScreen(bookingId: id)));
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Alerts.init(onTap: _openBooking);
  await api.restore();

  // Start checking for bookings while logged in; stop (and clear reminders) on logout.
  var wasLoggedIn = api.isLoggedIn;
  if (wasLoggedIn) Alerts.start();
  api.addListener(() {
    if (api.isLoggedIn == wasLoggedIn) return;
    wasLoggedIn = api.isLoggedIn;
    wasLoggedIn ? Alerts.start() : Alerts.stop();
  });

  runApp(const AdminApp());

  // Opened by tapping an alert while the app was closed.
  final launchId = await Alerts.launchedFromBooking();
  if (launchId != null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _openBooking(launchId));
  }
}

class AdminApp extends StatelessWidget {
  const AdminApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF4F46E5);
    return MaterialApp(
      title: 'Wandershots Admin',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark, useMaterial3: true),
      // Rebuilds when the user logs in/out or the token expires.
      home: ListenableBuilder(
        listenable: api,
        builder: (context, _) => api.isLoggedIn ? const HomeShell() : const LoginScreen(),
      ),
    );
  }
}
