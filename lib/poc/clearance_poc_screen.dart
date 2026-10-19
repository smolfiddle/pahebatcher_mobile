import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

const String kTargetUrl = 'https://animepahe.pw/';

const List<String> kChallengeMarkers = [
  'cdn-cgi/challenge-platform',
  'cf-chl',
  'Just a moment',
  'Checking your browser',
];

bool isChallengePage(String url, String? html) {
  return kChallengeMarkers.any(
    (marker) => url.contains(marker) || (html?.contains(marker) ?? false),
  );
}

class ClearanceSnapshot {
  const ClearanceSnapshot({
    required this.url,
    required this.title,
    required this.userAgent,
    required this.challengeDetected,
    required this.hasClearanceCookie,
    required this.cookieNames,
  });

  final String url;
  final String title;
  final String userAgent;
  final bool challengeDetected;
  final bool hasClearanceCookie;
  final List<String> cookieNames;

  bool get cleared => hasClearanceCookie && !challengeDetected;

  String toRedactedReport() {
    return [
      'url: $url',
      'title: $title',
      'userAgent: $userAgent',
      'challengeDetected: $challengeDetected',
      'hasCfClearance: $hasClearanceCookie',
      'cookieNames: ${cookieNames.join(', ')}',
    ].join('\n');
  }
}

class ClearancePocScreen extends StatefulWidget {
  const ClearancePocScreen({super.key});

  @override
  State<ClearancePocScreen> createState() => _ClearancePocScreenState();
}

class _ClearancePocScreenState extends State<ClearancePocScreen> {
  InAppWebViewController? _controller;
  ClearanceSnapshot? _snapshot;
  String? _error;
  bool _busy = true;

  Future<void> _capture(InAppWebViewController controller, WebUri? url) async {
    final currentUrl = url?.toString() ?? kTargetUrl;
    try {
      final html = await controller.getHtml() ?? '';
      final title =
          (await controller.evaluateJavascript(
            source: 'document.title',
          ))?.toString() ??
          '';
      final userAgent =
          (await controller.evaluateJavascript(
            source: 'navigator.userAgent',
          ))?.toString() ??
          '';
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(kTargetUrl),
        webViewController: controller,
      );
      final names = cookies.map((cookie) => cookie.name).toList()..sort();

      if (!mounted) return;
      setState(() {
        _snapshot = ClearanceSnapshot(
          url: currentUrl,
          title: title,
          userAgent: userAgent,
          challengeDetected: isChallengePage(currentUrl, html),
          hasClearanceCookie: names.contains('cf_clearance'),
          cookieNames: names,
        );
        _error = null;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _busy = false;
      });
    }
  }

  Future<void> _clearCookies() async {
    await CookieManager.instance().deleteAllCookies();
    await _controller?.reload();
  }

  Future<void> _copyReport() async {
    final report = _snapshot?.toRedactedReport() ?? 'no snapshot';
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Redacted report copied')));
  }

  Color _statusColor(ThemeData theme) {
    if (_error != null) return theme.colorScheme.error;
    if (_snapshot?.cleared ?? false) return Colors.green;
    if (_snapshot?.challengeDetected ?? false) return Colors.orange;
    return theme.colorScheme.onSurfaceVariant;
  }

  String _statusLabel() {
    if (_busy) return 'LOADING';
    if (_error != null) return 'ERROR';
    if (_snapshot?.cleared ?? false) return 'CLEARED';
    if (_snapshot?.challengeDetected ?? false) return 'CHALLENGE';
    return 'NO CLEARANCE';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snapshot = _snapshot;

    return Scaffold(
      appBar: AppBar(
        title: const Text('P0 Clearance PoC'),
        actions: [
          IconButton(
            tooltip: 'Reload page',
            onPressed: _controller == null ? null : () => _controller!.reload(),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Clear cookies and reload',
            onPressed: _controller == null ? null : _clearCookies,
            icon: const Icon(Icons.delete_outline),
          ),
          IconButton(
            tooltip: 'Copy redacted report',
            onPressed: snapshot == null ? null : _copyReport,
            icon: const Icon(Icons.copy),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            color: _statusColor(theme).withValues(alpha: 0.12),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.shield_outlined, color: _statusColor(theme)),
                    const SizedBox(width: 8),
                    Text(
                      _statusLabel(),
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: _statusColor(theme),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  snapshot == null
                      ? _error ?? 'Waiting for page load'
                      : 'cf_clearance: ${snapshot.hasClearanceCookie}'
                            ' | challenge: ${snapshot.challengeDetected}'
                            ' | cookies: ${snapshot.cookieNames.join(', ')}',
                  style: theme.textTheme.bodySmall,
                ),
                if (snapshot != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'UA: ${snapshot.userAgent}',
                    style: theme.textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    snapshot.url,
                    style: theme.textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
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
              initialUrlRequest: URLRequest(url: WebUri(kTargetUrl)),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                domStorageEnabled: true,
                useHybridComposition: true,
              ),
              onWebViewCreated: (controller) {
                _controller = controller;
              },
              onLoadStart: (controller, url) {
                setState(() {
                  _busy = true;
                });
              },
              onLoadStop: (controller, url) => _capture(controller, url),
              onReceivedError: (controller, request, error) {
                if (request.isForMainFrame ?? false) {
                  setState(() {
                    _error = '${error.type}: ${error.description}';
                    _busy = false;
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
