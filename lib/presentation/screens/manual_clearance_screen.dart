import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/errors.dart';
import '../providers/network_providers.dart';
import '../widgets/app_feedback.dart';

class ManualClearanceScreen extends ConsumerStatefulWidget {
  const ManualClearanceScreen({super.key});

  @override
  ConsumerState<ManualClearanceScreen> createState() =>
      _ManualClearanceScreenState();
}

class _ManualClearanceScreenState extends ConsumerState<ManualClearanceScreen> {
  final _cookieController = TextEditingController();
  final _userAgentController = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _cookieController.dispose();
    _userAgentController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(cloudflareRepositoryProvider)
          .setManual(_cookieController.text, _userAgentController.text);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on AppException catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.message;
      });
    } catch (_) {
      // Catch-all (swarm D3-13): a non-AppException used to leave _saving
      // true forever, wedging the button on "Saving...".
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'Could not save the clearance. Please try again.';
      });
    }
  }

  Future<void> _clear() async {
    // Confirm first (swarm D3-13): this destroys the only working
    // clearance in one tap.
    final confirmed = await showConfirmDialog(
      context,
      title: 'Clear stored clearance?',
      content:
          'The stored browser cookie will be deleted. The next protected '
          'request will ask you to solve the browser check again.',
      confirmLabel: 'Clear',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await ref.read(cloudflareRepositoryProvider).invalidate();
    if (!mounted) return;
    setState(() {
      _cookieController.clear();
      _userAgentController.clear();
      _error = null;
    });
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Stored clearance cleared')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Manual clearance')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Get these from a desktop browser where AnimePahe already works:',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          Text(
            '1. Open DevTools (F12) on animepahe.pw\n'
            '2. Application, Cookies, copy the cf_clearance value\n'
            '3. Console, run navigator.userAgent, copy the result',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('manual-cookie-field'),
            controller: _cookieController,
            decoration: const InputDecoration(
              labelText: 'cf_clearance value',
              border: OutlineInputBorder(),
            ),
            minLines: 1,
            maxLines: 3,
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('manual-ua-field'),
            controller: _userAgentController,
            decoration: const InputDecoration(
              labelText: 'User-Agent',
              border: OutlineInputBorder(),
            ),
            minLines: 1,
            maxLines: 3,
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            key: const ValueKey('manual-clearance-save'),
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.lock_outline),
            label: Text(_saving ? 'Saving...' : 'Save clearance'),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: _saving ? null : _clear,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Clear stored clearance'),
          ),
          const SizedBox(height: 16),
          Text(
            'The cookie is stored in the Android keystore and never logged.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
