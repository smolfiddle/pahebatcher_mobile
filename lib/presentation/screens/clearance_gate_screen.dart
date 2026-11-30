import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/clearance_gate_providers.dart';
import '../providers/network_providers.dart';
import 'challenge_screen.dart';
import 'manual_clearance_screen.dart';

/// Shown once after onboarding when no valid clearance exists. The site needs
/// Cloudflare clearance for search, watchlist relinking and streaming, so we
/// ask up front — but the user can dismiss and keep using the offline parts
/// of the app (2026-12-01).
class ClearanceGateScreen extends ConsumerWidget {
  const ClearanceGateScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> solve() async {
      final solved = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (context) => const ChallengeScreen()),
      );
      if (solved == true) {
        ref.invalidate(clearanceBootstrapProvider);
        ref.read(clearanceGateProvider.notifier).state = true;
      }
    }

    Future<void> manual() async {
      final saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (context) => const ManualClearanceScreen()),
      );
      if (saved == true) {
        ref.invalidate(clearanceBootstrapProvider);
        ref.read(clearanceGateProvider.notifier).state = true;
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Browser check'),
        actions: [
          TextButton(
            key: const ValueKey('clearance-gate-skip'),
            onPressed: () =>
                ref.read(clearanceGateProvider.notifier).state = true,
            child: const Text('Skip for now'),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.shield_outlined,
                size: 72,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                'One browser check unlocks the app',
                style: Theme.of(context).textTheme.headlineSmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                'AnimePahe uses Cloudflare. Solving the check here enables '
                'search, watchlist relinking and streaming. The cookie is '
                'stored in the device keystore. You can skip and do it later '
                'from Settings.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 28),
              FilledButton.icon(
                key: const ValueKey('clearance-gate-solve'),
                onPressed: solve,
                icon: const Icon(Icons.open_in_new),
                label: const Text('Solve browser check'),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                key: const ValueKey('clearance-gate-manual'),
                onPressed: manual,
                icon: const Icon(Icons.key_outlined),
                label: const Text('Enter cookie manually'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
