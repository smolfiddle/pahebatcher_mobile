import 'package:flutter/material.dart';

import '../../domain/errors.dart';
import '../screens/challenge_screen.dart';

Future<bool> launchChallengeFlow(BuildContext context) async {
  final solved = await Navigator.of(context).push<bool>(
    MaterialPageRoute(builder: (context) => const ChallengeScreen()),
  );
  return solved ?? false;
}

class ErrorView extends StatelessWidget {
  const ErrorView({
    super.key,
    required this.error,
    required this.onRetry,
    this.compact = false,
  });

  final AppException error;
  final Future<void> Function() onRetry;
  final bool compact;

  Future<void> _solveThenRetry(BuildContext context) async {
    final solved = await launchChallengeFlow(context);
    if (solved) {
      await onRetry();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isChallenge = error is ChallengeRequiredException;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          isChallenge ? Icons.shield_outlined : Icons.cloud_off_outlined,
          size: compact ? 40 : 64,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 12),
        Text(
          isChallenge ? 'Browser check required' : 'Something went wrong',
          style: theme.textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          isChallenge
              ? 'AnimePahe asked for a Cloudflare check. Solve it once and '
                    'the app remembers the cookie.'
              : error.message,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 16),
        if (isChallenge)
          FilledButton.icon(
            key: const ValueKey('error-solve-challenge'),
            onPressed: () => _solveThenRetry(context),
            icon: const Icon(Icons.open_in_new),
            label: const Text('Solve browser check'),
          )
        else
          FilledButton.icon(
            key: const ValueKey('error-retry'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('Retry'),
          ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => launchChallengeFlow(context),
          child: const Text('Use manual cookie instead'),
        ),
      ],
    );

    if (compact) {
      return Padding(padding: const EdgeInsets.all(16), child: content);
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(child: content),
    );
  }
}
