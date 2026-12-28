import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../alerts/alerts_screen.dart';
import '../dashboard/dashboard_screen.dart';
import '../settings/settings_screen.dart';

/// Kerangka utama dengan navigasi bawah: Dashboard, Alert, Pengaturan.
class HomeShell extends ConsumerWidget {
  const HomeShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeAlerts = ref.watch(activeAlertCountProvider);
    // Tab aktif di provider agar ketukan notifikasi push bisa
    // mengarahkan ke tab Alert.
    final index = ref.watch(homeTabProvider);
    return Scaffold(
      body: IndexedStack(
        index: index,
        children: [
          DashboardScreen(active: index == 0),
          AlertsScreen(active: index == 1),
          const SettingsScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: (i) =>
            ref.read(homeTabProvider.notifier).select(i),
        destinations: [
          const NavigationDestination(
            icon: Icon(LucideIcons.layoutDashboard),
            label: 'Dashboard',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: activeAlerts > 0,
              label: Text('$activeAlerts'),
              child: const Icon(LucideIcons.bell),
            ),
            label: 'Alert',
          ),
          const NavigationDestination(
            icon: Icon(LucideIcons.settings),
            label: 'Pengaturan',
          ),
        ],
      ),
    );
  }
}
