import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/download_task.dart';
import '../providers/download_providers.dart';
import '../screens/downloads_screen.dart';
import '../screens/search_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/watchlist_screen.dart';
import '../widgets/active_stream_banner.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _index = 0;

  void _onTabSelected(int value) {
    setState(() => _index = value);
    // Re-validate completed outputs whenever the Downloads tab becomes
    // visible again (swarm D3-11): IndexedStack keeps the screen alive,
    // so its initState-only check never re-ran and files deleted outside
    // the app stayed "completed" in the UI. validateOutputs has its own
    // one-minute guard, so casual tab-hopping stays cheap.
    if (value == 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          final repository = await ref.read(downloadRepositoryProvider.future);
          await repository.validateOutputs();
        } catch (_) {
          // Best-effort; the refresh button still forces a pass.
        }
      });
    }
  }

  static const List<Widget> _screens = [
    SearchScreen(),
    DownloadsScreen(),
    WatchlistScreen(),
    SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    // Failed downloads need attention from any tab (2026-12-10 QoL).
    final failedCount =
        (ref.watch(downloadsProvider).valueOrNull ?? const <DownloadTask>[])
            .where((task) => task.state == TaskState.failed)
            .length;
    return Scaffold(
      body: Column(
        children: [
          const ActiveStreamBanner(),
          Expanded(
            child: IndexedStack(index: _index, children: _screens),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _onTabSelected,
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.search_outlined),
            selectedIcon: Icon(Icons.search),
            label: 'Search',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: failedCount > 0,
              label: Text('$failedCount'),
              child: const Icon(Icons.download_outlined),
            ),
            selectedIcon: Badge(
              isLabelVisible: failedCount > 0,
              label: Text('$failedCount'),
              child: const Icon(Icons.download),
            ),
            label: 'Downloads',
          ),
          const NavigationDestination(
            icon: Icon(Icons.bookmark_outline),
            selectedIcon: Icon(Icons.bookmark),
            label: 'Watchlist',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
