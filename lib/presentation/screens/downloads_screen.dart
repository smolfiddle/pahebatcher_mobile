import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Downloads')),
      body: const EmptyState(
        title: 'No downloads yet',
        message: 'Queued episodes and progress appear here once the download '
            'engine lands in Phase 3.',
      ),
    );
  }
}
