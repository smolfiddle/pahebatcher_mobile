import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

class WatchlistScreen extends StatelessWidget {
  const WatchlistScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Watchlist')),
      body: const EmptyState(
        title: 'Watchlist is empty',
        message: 'Tracked anime and new-episode checks arrive in Phase 5.',
      ),
    );
  }
}
