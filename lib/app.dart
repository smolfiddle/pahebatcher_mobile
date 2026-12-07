import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'presentation/providers/clearance_gate_providers.dart';
import 'presentation/providers/config_providers.dart';
import 'presentation/providers/network_providers.dart';
import 'presentation/screens/clearance_gate_screen.dart';
import 'presentation/screens/onboarding_screen.dart';
import 'presentation/shell/home_shell.dart';
import 'presentation/widgets/app_logo.dart';
import 'presentation/widgets/error_view.dart';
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
      // Paint the Android system navigation bar with the same color as the
      // in-app NavigationBar (theme token above). Without this, Android 12
      // renders the gesture bar area black under the tab bar. Contrast
      // enforcement is off so Android does not add its own dark scrim
      // behind the gesture bar in light themes.
      builder: (context, child) {
        final brightness = MediaQuery.platformBrightnessOf(context);
        final scheme = buildAppTheme(brightness).colorScheme;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            systemNavigationBarColor: scheme.surfaceContainer,
            systemNavigationBarIconBrightness: brightness == Brightness.dark
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarContrastEnforced: false,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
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
      loading: () => const Scaffold(body: Center(child: AppLogo(height: 96))),
      error: (error, stackTrace) => Scaffold(
        body: ProviderErrorView(
          error: error,
          onRetry: () => ref.invalidate(configControllerProvider),
        ),
      ),
    );
  }
}
