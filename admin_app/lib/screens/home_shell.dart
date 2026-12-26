import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'admins_screen.dart';
import 'bookings_screen.dart';
import 'calendar_screen.dart';
import 'cms_screen.dart';
import 'dashboard_screen.dart';
import 'inventory_screen.dart';
import 'messages_screen.dart';
import 'packages_screen.dart';
import 'portfolio_screen.dart';
import 'sales_screen.dart';
import 'settings_screen.dart';

class _Section {
  const _Section(this.title, this.icon, this.builder, {this.superOnly = false, this.group});
  final String title;
  final IconData icon;
  final Widget Function() builder;
  final bool superOnly;
  final String? group;
}

final _sections = <_Section>[
  _Section('Dashboard', Icons.dashboard_outlined, () => const DashboardScreen()),
  _Section('Bookings', Icons.event_note_outlined, () => const BookingsScreen(), group: 'Operations'),
  _Section('Calendar', Icons.calendar_month_outlined, () => const CalendarScreen()),
  _Section('Inquiries', Icons.mail_outline, () => const MessagesScreen()),
  _Section('Sales', Icons.payments_outlined, () => const SalesScreen()),
  _Section('Inventory', Icons.inventory_2_outlined, () => const InventoryScreen()),
  _Section('Portfolio', Icons.photo_library_outlined, () => const PortfolioScreen(), group: 'Website'),
  _Section('Packages & Pricing', Icons.sell_outlined, () => const PackagesScreen()),
  _Section('Website Content', Icons.web_outlined, () => const CmsScreen()),
  _Section('Settings', Icons.settings_outlined, () => const SettingsScreen(), group: 'System'),
  _Section('Admin Accounts', Icons.admin_panel_settings_outlined, () => const AdminsScreen(),
      superOnly: true),
];

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  List<_Section> get _visible => _sections.where((s) => !s.superOnly || api.isSuperAdmin).toList();

  void _open(int i) {
    setState(() => _index = i);
    Navigator.of(context).maybePop();
  }

  Future<void> _logout() async {
    if (await confirm(context, 'Log out?', 'You will need your password to log in again.',
        action: 'Log out')) {
      await api.logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final sections = _visible;
    final current = sections[_index.clamp(0, sections.length - 1)];
    final wide = MediaQuery.sizeOf(context).width >= 900;

    final drawer = NavigationDrawer(
      selectedIndex: _index,
      onDestinationSelected: _open,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 16, 4),
          child: Text('Wandershots Admin', style: Theme.of(context).textTheme.titleMedium),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 16, 8),
          child: Text(
            '${api.user?['first_name'] ?? api.user?['username'] ?? ''} · '
            '${api.isSuperAdmin ? 'Super admin' : 'Admin'}',
            style: TextStyle(color: Theme.of(context).colorScheme.outline),
          ),
        ),
        for (final s in sections) ...[
          if (s.group != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(28, 16, 16, 8),
              child: Text(s.group!, style: Theme.of(context).textTheme.labelMedium),
            ),
          NavigationDrawerDestination(icon: Icon(s.icon), label: Text(s.title)),
        ],
        const Divider(indent: 28, endIndent: 28),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ListTile(leading: const Icon(Icons.logout), title: const Text('Log out'), onTap: _logout),
        ),
      ],
    );

    final body = KeyedSubtree(key: ValueKey(current.title), child: current.builder());

    if (wide) {
      return Scaffold(
        body: Row(children: [
          SizedBox(width: 300, child: drawer),
          const VerticalDivider(width: 1),
          Expanded(child: Scaffold(appBar: AppBar(title: Text(current.title)), body: body)),
        ]),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(current.title)),
      drawer: drawer,
      body: body,
    );
  }
}
