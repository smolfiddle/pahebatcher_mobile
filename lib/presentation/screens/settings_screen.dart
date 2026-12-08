import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/clearance_store.dart';
import '../../domain/models/app_config.dart';
import '../providers/config_providers.dart';
import '../providers/network_providers.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_logo.dart';
import '../widgets/error_view.dart';
import 'manual_clearance_screen.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final configAsync = ref.watch(configControllerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: configAsync.when(
        data: (config) => _SettingsBody(config: config),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, stackTrace) => ProviderErrorView(
          error: error,
          onRetry: () => ref.invalidate(configControllerProvider),
        ),
      ),
    );
  }
}

class _SettingsBody extends ConsumerWidget {
  const _SettingsBody({required this.config});

  final AppConfig config;

  Future<void> _update(
    BuildContext context,
    WidgetRef ref,
    AppConfig Function(AppConfig) transform,
  ) async {
    try {
      await ref.read(configControllerProvider.notifier).update(transform);
    } on Object catch (error) {
      // The controller rolled the optimistic value back; say so instead of
      // silently appearing to apply (swarm A4-08/D3-18).
      if (context.mounted) {
        showAppSnackBar(
          context,
          'Setting not saved: ${friendlyErrorMessage(error)}',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        const _SectionHeader('Downloads'),
        ListTile(
          title: const Text('Preferred quality'),
          subtitle: Text(config.quality.label),
          trailing: DropdownButton<VideoQuality>(
            key: const ValueKey('settings-quality'),
            // ≥48dp tap target (swarm D3-16): the bare button was a thumb
            // magnet for misses.
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            value: config.quality,
            onChanged: (value) {
              if (value == null) return;
              _update(
                context,
                ref,
                (current) => current.copyWith(quality: value),
              );
            },
            items: VideoQuality.values
                .map(
                  (quality) => DropdownMenuItem(
                    value: quality,
                    child: Text(quality.label),
                  ),
                )
                .toList(),
          ),
        ),
        ListTile(
          title: const Text('Audio variant'),
          subtitle: const Text('Applies to new queued downloads'),
          trailing: SegmentedButton<AudioVariant>(
            key: const ValueKey('settings-audio'),
            segments: const [
              ButtonSegment(value: AudioVariant.sub, label: Text('SUB')),
              ButtonSegment(value: AudioVariant.dub, label: Text('DUB')),
            ],
            selected: {
              config.audio == AudioVariant.dub
                  ? AudioVariant.dub
                  : AudioVariant.sub,
            },
            onSelectionChanged: (selection) {
              _update(
                context,
                ref,
                (current) => current.copyWith(audio: selection.first),
              );
            },
          ),
        ),
        _SliderTile(
          key: const ValueKey('settings-max-parallel'),
          title: 'Parallel episodes',
          value: config.maxParallel,
          min: 1,
          max: AppConfig.maxParallelCeiling,
          label: '${config.maxParallel}',
          onChanged: (value) => _update(
            context,
            ref,
            (current) => current.copyWith(maxParallel: value),
          ),
        ),
        _SliderTile(
          key: const ValueKey('settings-hls-workers'),
          title: 'Segment workers per episode',
          value: config.hlsWorkers,
          min: 1,
          max: AppConfig.hlsWorkersCeiling,
          label: '${config.hlsWorkers}',
          onChanged: (value) => _update(
            context,
            ref,
            (current) => current.copyWith(hlsWorkers: value),
          ),
        ),
        _SliderTile(
          key: const ValueKey('settings-resolve-ahead'),
          title: 'Resolve-ahead buffer',
          value: config.resolveAhead,
          min: 0,
          max: AppConfig.resolveAheadCeiling,
          label: '${config.resolveAhead}',
          onChanged: (value) => _update(
            context,
            ref,
            (current) => current.copyWith(resolveAhead: value),
          ),
        ),
        SwitchListTile(
          key: const ValueKey('settings-keep-temp'),
          title: const Text('Keep segment files'),
          subtitle: const Text('Retain temp segments after assembly'),
          value: config.keepTemp,
          onChanged: (value) => _update(
            context,
            ref,
            (current) => current.copyWith(keepTemp: value),
          ),
        ),
        SwitchListTile(
          key: const ValueKey('settings-auto-retry'),
          title: const Text('Automatic retries'),
          subtitle: const Text('Exponential backoff on failed segments'),
          value: config.autoRetry,
          onChanged: (value) => _update(
            context,
            ref,
            (current) => current.copyWith(autoRetry: value),
          ),
        ),
        const _SectionHeader('Network and cache'),
        ListTile(
          title: const Text('Search cache TTL'),
          trailing: DropdownButton<int>(
            key: const ValueKey('settings-cache-ttl'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            value: config.cacheTtlMinutes,
            onChanged: (value) {
              if (value == null) return;
              _update(
                context,
                ref,
                (current) => current.copyWith(cacheTtlMinutes: value),
              );
            },
            items: const [5, 15, 30, 60]
                .map(
                  (minutes) => DropdownMenuItem(
                    value: minutes,
                    child: Text('$minutes min'),
                  ),
                )
                .toList(),
          ),
        ),
        ListTile(
          title: const Text('Clearance validity'),
          trailing: DropdownButton<int>(
            key: const ValueKey('settings-clearance-ttl'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            value: config.clearanceTtlHours,
            onChanged: (value) {
              if (value == null) return;
              _update(
                context,
                ref,
                (current) => current.copyWith(clearanceTtlHours: value),
              );
            },
            items: const [6, 12, 24, 48]
                .map(
                  (hours) =>
                      DropdownMenuItem(value: hours, child: Text('$hours h')),
                )
                .toList(),
          ),
        ),
        const _SectionHeader('Cloudflare clearance'),
        const _ClearanceStatusTile(),
        const _SectionHeader('Storage'),
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Download location'),
          // Read-only display (this value comes from the config file); the
          // repository reads it once at startup, so say so instead of
          // looking like a tappable picker (swarm D3-16/A4-11).
          subtitle: Text(
            config.outputDir.isEmpty
                ? 'Default app storage (no permission needed)'
                : '${config.outputDir} · applies on next app restart',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const _SectionHeader('Diagnostics'),
        ListTile(
          key: const ValueKey('settings-config-dump'),
          leading: const Icon(Icons.data_object),
          title: const Text('Config snapshot'),
          subtitle: const Text('Copy the redacted current config'),
          onTap: () => _copyConfig(context),
        ),
        const _SectionHeader('About'),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              AppLogo(height: 56, semanticLabel: 'PaheBatcher'),
              SizedBox(width: 16),
              Expanded(
                child: Text(
                  'PaheBatcher 1.2.5\n'
                  'Flutter Android port of the pahebatcher CLI.',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  Future<void> _copyConfig(BuildContext context) async {
    // No secret-shaped fields exist in AppConfig anymore (swarm A4-07);
    // the snapshot is safe to copy as-is.
    final redacted = Map<String, dynamic>.from(config.toJson());
    await Clipboard.setData(
      ClipboardData(text: const JsonEncoder.withIndent('  ').convert(redacted)),
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Config copied to clipboard')));
  }
}

class _ClearanceStatusTile extends ConsumerStatefulWidget {
  const _ClearanceStatusTile();

  @override
  ConsumerState<_ClearanceStatusTile> createState() =>
      _ClearanceStatusTileState();
}

class _ClearanceStatusTileState extends ConsumerState<_ClearanceStatusTile> {
  Future<Clearance?>? _future;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    _future = ref.read(cloudflareRepositoryProvider).current(force: true);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _future,
      builder: (context, snapshot) {
        final clearance = snapshot.data;
        return ListTile(
          key: const ValueKey('settings-manual-clearance'),
          leading: Icon(
            clearance == null ? Icons.lock_outline : Icons.lock,
            color: clearance == null ? null : Colors.green,
          ),
          title: const Text('Manual cookie entry'),
          subtitle: Text(
            clearance == null
                ? 'No stored clearance. The app asks when the site requires it.'
                : '${clearance.manual ? 'Manual' : 'Captured'} cookie stored '
                      '${clearance.capturedAt.toLocal().toString().substring(0, 16)}',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            await Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (context) => const ManualClearanceScreen(),
              ),
            );
            if (mounted) setState(_refresh);
          },
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

class _SliderTile extends StatefulWidget {
  const _SliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.onChanged,
  });

  final String title;
  final int value;
  final int min;
  final int max;
  final String label;
  final ValueChanged<int> onChanged;

  @override
  State<_SliderTile> createState() => _SliderTileState();
}

class _SliderTileState extends State<_SliderTile> {
  // Local drag state; the config write commits on release (P6.5 PERF-01) so
  // a slider sweep is one save, not one per tick.
  late int _value = widget.value;
  bool _dragging = false;

  @override
  void didUpdateWidget(_SliderTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.value != oldWidget.value) {
      _value = widget.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text('${widget.title}: $_value'),
      subtitle: Slider(
        value: _value.toDouble(),
        min: widget.min.toDouble(),
        max: widget.max.toDouble(),
        divisions: widget.max - widget.min,
        label: '$_value',
        onChanged: (raw) {
          setState(() {
            _dragging = true;
            _value = raw.round();
          });
        },
        onChangeEnd: (raw) {
          setState(() => _dragging = false);
          widget.onChanged(raw.round());
        },
      ),
    );
  }
}
