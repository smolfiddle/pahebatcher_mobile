import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'presentation/providers/clearance_gate_providers.dart';
import 'presentation/providers/config_providers.dart';
import 'presentation/providers/network_providers.dart';
import 'presentation/screens/clearance_gate_screen.dart';
import 'presentation/screens/onboarding_screen.dart';
import 'presentation/shell/home_shell.dart';
import 'presentation/widgets/app_logo.dart';
import 'theme/app_theme.dart';

class PaheBatcherApp extends StatelessWidget {
  const PaheBatcherApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PaheBatcher',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      home: const _AppRoot(),
    );
  }
}

class _AppRoot extends ConsumerWidget {
  const _AppRoot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(configControllerProvider);
    final hasClearance = ref.watch(clearanceValidProvider);
    final gateDismissed = ref.watch(clearanceGateProvider);
    return config.when(
      data: (value) {
        if (!value.onboardingSeen) return const OnboardingScreen();
        if (!hasClearance && !gateDismissed) {
          return const ClearanceGateScreen();
        }
        return const HomeShell();
      },
      loading: () => const Scaffold(
        body: Center(child: AppLogo(height: 96)),
      ),
      error: (error, stackTrace) => Scaffold(
        body: Center(child: Text('Could not load settings: $error')),
      ),
    );
  }
}
