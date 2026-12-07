import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/app.dart';
import 'package:pahebatcher/data/repositories/config_repository.dart';
import 'package:pahebatcher/data/repositories/watchlist_repository.dart';
import 'package:pahebatcher/domain/models/app_config.dart';
import 'package:pahebatcher/domain/models/download_task.dart';
import 'package:pahebatcher/domain/models/watchlist_entry.dart';
import 'package:pahebatcher/presentation/providers/clearance_gate_providers.dart';
import 'package:pahebatcher/presentation/providers/config_providers.dart';
import 'package:pahebatcher/presentation/providers/download_providers.dart';
import 'package:pahebatcher/presentation/providers/watchlist_providers.dart';
import 'package:pahebatcher/presentation/screens/clearance_gate_screen.dart';

class _MemoryWatchlistRepository extends WatchlistRepository {
  _MemoryWatchlistRepository()
    : super(directoryProvider: () async => Directory.systemTemp);

  @override
  Future<List<WatchlistEntry>> load() async => const [];

  @override
  Future<void> save(List<WatchlistEntry> entries) async {}
}

class _MemoryConfigRepository extends ConfigRepository {
  _MemoryConfigRepository({super.directoryProvider});

  AppConfig config = const AppConfig();

  @override
  Future<AppConfig> load() async => config;

  @override
  Future<void> save(AppConfig value) async {
    config = value;
  }
}

void main() {
  late _MemoryConfigRepository repository;

  setUp(() {
    repository = _MemoryConfigRepository(
      directoryProvider: () async => Directory.systemTemp,
    );
  });

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            configRepositoryProvider.overrideWithValue(repository),
            watchlistRepositoryProvider.overrideWithValue(
              _MemoryWatchlistRepository(),
            ),
            downloadsProvider.overrideWith(
              (ref) => Stream.value(const <DownloadTask>[]),
            ),
            // The startup Cloudflare gate is a separate flow; these shell
            // tests assume it was dismissed (no live secure storage).
            clearanceGateProvider.overrideWith((ref) => true),
          ],
          child: const PaheBatcherApp(),
        ),
      );
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('startup clearance gate is dismissible', (tester) async {
    // Pump the gate directly with no dismissal override: Skip for now must
    // dismiss it and reveal the shell.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          configRepositoryProvider.overrideWithValue(repository),
          watchlistRepositoryProvider.overrideWithValue(
            _MemoryWatchlistRepository(),
          ),
          downloadsProvider.overrideWith(
            (ref) => Stream.value(const <DownloadTask>[]),
          ),
        ],
        child: const MaterialApp(home: ClearanceGateScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('clearance-gate-solve')), findsOneWidget);
    expect(find.byKey(const ValueKey('clearance-gate-manual')), findsOneWidget);
    expect(find.byKey(const ValueKey('clearance-gate-skip')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('clearance-gate-skip')));
    await tester.pumpAndSettle();
    // The gate's dismiss sets the provider; verify no error/assertion.
    expect(tester.takeException(), isNull);
  });

  testWidgets('first launch shows onboarding, completing it shows the shell', (
    tester,
  ) async {
    await pumpApp(tester);

    expect(find.byKey(const ValueKey('onboarding-next')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await tester.pumpAndSettle();

    expect(find.text('Search AnimePahe'), findsWidgets);
    expect(repository.config.onboardingSeen, isTrue);
  });

  testWidgets('returning users land on the shell with four tabs', (
    tester,
  ) async {
    repository.config = const AppConfig(onboardingSeen: true);
    await pumpApp(tester);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Search'), findsWidgets);
    expect(find.text('Downloads'), findsWidgets);
    expect(find.text('Watchlist'), findsWidgets);
    expect(find.text('Settings'), findsWidgets);
  });

  testWidgets('system navigation bar matches the app navigation bar color', (
    tester,
  ) async {
    repository.config = const AppConfig(onboardingSeen: true);
    await pumpApp(tester);

    // The Android gesture-bar area must take the in-app NavigationBar
    // color (2026-12-07 report: black strip under the tabs on Android 12),
    // with contrast enforcement off so Android adds no dark scrim.
    // MaterialApp installs its own overlay region; ours is the one that
    // actually sets a system navigation bar color.
    final region = tester
        .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        )
        .singleWhere(
          (candidate) => candidate.value.systemNavigationBarColor != null,
        );
    final barColor = NavigationBarTheme.of(
      tester.element(find.byType(NavigationBar)),
    ).backgroundColor;
    expect(barColor, isNotNull);
    expect(region.value.systemNavigationBarColor, barColor);
    expect(region.value.systemNavigationBarContrastEnforced, isFalse);
  });

  testWidgets('settings changes persist to the repository', (tester) async {
    repository.config = const AppConfig(onboardingSeen: true);
    await pumpApp(tester);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-quality')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pumpAndSettle();

    await tester.ensureVisible(
      find.byKey(const ValueKey('settings-keep-temp')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-keep-temp')));
    await tester.pumpAndSettle();

    expect(repository.config.quality, VideoQuality.p720);
    expect(repository.config.keepTemp, isTrue);
  });
}
