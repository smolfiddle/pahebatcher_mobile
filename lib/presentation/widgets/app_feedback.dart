import 'package:flutter/material.dart';

import '../../domain/errors.dart';

/// Single snackbar entry point (swarm D3-18): hide-before-show so rapid
/// actions never stack stale messages, and callers pass already-friendly
/// copy (see [friendlyErrorMessage]) instead of raw exception text.
void showAppSnackBar(
  BuildContext context,
  String message, {
  SnackBarAction? action,
}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), action: action));
}

/// User-safe error copy: AppException messages are written for users;
/// anything else is an internal detail and must not reach the UI verbatim.
String friendlyErrorMessage(Object error) => error is AppException
    ? error.message
    : 'Something went wrong. Please try again.';

/// Shared confirmation dialog (swarm D3-14/20): destructive actions get an
/// error-colored confirm button so they cannot be mistaken for safe ones.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String content,
  required String confirmLabel,
  String cancelLabel = 'Keep',
  bool destructive = false,
  Key? confirmKey,
}) async {
  final theme = Theme.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(cancelLabel),
        ),
        FilledButton(
          key: confirmKey,
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: theme.colorScheme.error,
                  foregroundColor: theme.colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Shared modal progress dialog (swarm D3-20): spinner + message, with an
/// optional Cancel action bound to the underlying operation's token.
class BusyDialog extends StatelessWidget {
  const BusyDialog({super.key, required this.message, this.onCancel});

  final String message;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Row(
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 16),
          Expanded(child: Text(message)),
        ],
      ),
      actions: [
        if (onCancel != null)
          TextButton(
            key: const ValueKey('busy-dialog-cancel'),
            onPressed: onCancel,
            child: const Text('Cancel'),
          ),
      ],
    );
  }
}
