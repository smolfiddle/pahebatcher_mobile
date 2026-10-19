import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/http/challenge_detection.dart';
import '../providers/network_providers.dart';
import 'manual_clearance_screen.dart';

class ChallengeScreen extends ConsumerStatefulWidget {
  const ChallengeScreen({super.key, this.targetUrl});

  final Uri? targetUrl;

  @override
  ConsumerState<ChallengeScreen> createState() => _ChallengeScreenState();
}

class _ChallengeScreenState extends ConsumerState<ChallengeScreen> {
  InAppWebViewController? _controller;
  bool _busy = true;
  bool _cleared = false;
  bool _saving = false;
  String? _error;
  String _status = 'Waiting for page load';

  String get _url => (widget.targetUrl ?? Uri.parse(kTargetUrl)).toString();

  Future<void> _capture(InAppWebViewController controller, WebUri? url) async {
    final currentUrl = url?.toString() ?? _url;
    try {
      final html = await controller.getHtml() ?? '';
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(_url),
        webViewController: controller,
      );
      final clearanceCookie = cookies
          .where((cookie) => cookie.name == 'cf_clearance')
          .firstOrNull;
      final challenge = isChallengePage(currentUrl, html);
      if (kDebugMode) {
        debugPrint(
          'Challenge capture ${Uri.tryParse(currentUrl)?.host} '
          'hasCookie=${clearanceCookie != null} challenge=$challenge',
        );
      }

      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = null;
        if (clearanceCookie == null) {
          _status = 'Waiting for cf_clearance cookie';
        } else if (challenge) {
          _status = 'Solving challenge, keep this screen open';
        } else {
          _status = 'Clearance captured';
        }
      });

      if (clearanceCookie != null && !challenge) {
        await _save(
          controller,
          cookieValue: clearanceCookie.value ?? '',
          pageUrl: currentUrl,
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error.toString();
        _status = 'Could not read cookies';
      });
    }
  }

  Future<void> _save(
    InAppWebViewController controller, {
    required String cookieValue,
    required String pageUrl,
  }) async {
    if (_saving || _cleared) return;
    if (cookieValue.isEmpty) return;
    setState(() {
      _saving = true;
      _status = 'Saving clearance';
    });

    final repo = ref.read(cloudflareRepositoryProvider);
    final userAgent =
        (await controller.evaluateJavascript(source: 'navigator.userAgent'))
            ?.toString() ??
        '';

    final existing = await repo.current(force: true);
    var shouldStore = true;
    if (existing?.manual ?? false) {
      shouldStore =
          await _askReplaceManual() ?? false;
    }

    if (shouldStore) {
      final stored = await repo.saveFromWebView(
        cookieValue: cookieValue,
        userAgent: userAgent,
        force: true,
      );
      if (!stored && mounted) {
        _showSnack('Manual clearance kept');
      }
    } else if (mounted) {
      _showSnack('Manual clearance kept');
    }

    if (!mounted) return;
    setState(() {
      _cleared = true;
      _saving = false;
      _status = shouldStore ? 'Clearance saved' : 'Manual clearance kept';
    });
    Navigator.of(context).pop(true);
  }

  Future<bool?> _askReplaceManual() {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Replace manual clearance?'),
        content: const Text(
          'You entered a manual clearance earlier. Replace it with the '
          'freshly captured WebView cookie?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep manual'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openManual() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (context) => const ManualClearanceScreen()),
    );
    if ((saved ?? false) && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Browser check'),
        actions: [
          IconButton(
            tooltip: 'Reload',
            onPressed: _controller == null ? null : () => _controller!.reload(),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Enter cookie manually',
            onPressed: _openManual,
            icon: const Icon(Icons.keyboard_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: theme.colorScheme.primary.withValues(alpha: 0.08),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (_busy || _saving)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        _error == null
                            ? Icons.shield_outlined
                            : Icons.error_outline,
                        color: _error == null
                            ? theme.colorScheme.primary
                            : theme.colorScheme.error,
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _status,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'AnimePahe uses a Cloudflare check. Solve it once here and '
                  'the app stores the cookie in the device keystore.',
                  style: theme.textTheme.bodySmall,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri(_url)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                useHybridComposition: true,
                allowFileAccess: false,
                allowContentAccess: false,
              ),
              onWebViewCreated: (controller) {
                _controller = controller;
              },
              onLoadStart: (controller, url) {
                setState(() {
                  _busy = true;
                  _status = 'Loading ${url?.host ?? ''}';
                });
              },
              onLoadStop: (controller, url) => _capture(controller, url),
              onReceivedError: (controller, request, error) {
                if (request.isForMainFrame ?? false) {
                  setState(() {
                    _error = '${error.type}: ${error.description}';
                    _busy = false;
                    _status = 'Page failed to load';
                  });
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
