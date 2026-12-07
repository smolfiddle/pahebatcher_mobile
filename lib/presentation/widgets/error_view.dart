import 'package:flutter/material.dart';

import '../../domain/errors.dart';
import '../screens/challenge_screen.dart';
import '../screens/manual_clearance_screen.dart';

/// Error surface for provider errors that are not [AppException]s (swarm
/// D3-08): friendly copy plus a working retry, instead of raw `$error`
/// text with no recovery path. AppExceptions delegate to [ErrorView].
class ProviderErrorView extends StatelessWidget {
  const ProviderErrorView({
    super.key,
    required this.error,
    required this.onRetry,
  });

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final appError = error;
    if (appError is AppException) {
      return ErrorView(error: appError, onRetry: () async => onRetry());
    }
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 64,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text('Something went wrong', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'This part of the app could not load. You can try again.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('provider-error-retry'),
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}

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

  /// Manual-cookie escape hatch (swarm D3-02): this used to open the
  /// WebView challenge flow it claims to replace. It now opens the actual
  /// manual entry screen, scoped to challenge errors.
  Future<void> _manualThenRetry(BuildContext context) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (context) => const ManualClearanceScreen()),
    );
    if (saved == true) {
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
        if (isChallenge) ...[
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey('error-manual-cookie'),
            onPressed: () => _manualThenRetry(context),
            child: const Text('Use manual cookie instead'),
          ),
        ],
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
