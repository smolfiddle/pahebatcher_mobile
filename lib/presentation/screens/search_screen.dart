import 'package:flutter/material.dart';

import '../widgets/empty_state.dart';

class SearchScreen extends StatelessWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: const EmptyState(
        title: 'Search AnimePahe',
        message: 'Search arrives with the scraping layer in Phase 2.',
      ),
    );
  }
}
