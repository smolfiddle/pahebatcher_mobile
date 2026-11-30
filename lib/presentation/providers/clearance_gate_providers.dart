import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the startup Cloudflare check prompt has been dismissed for this
/// session. Dismissing never clears a previously stored clearance — it only
/// stops the prompt from reappearing until the app restarts.
final clearanceGateProvider = StateProvider<bool>((ref) => false);
