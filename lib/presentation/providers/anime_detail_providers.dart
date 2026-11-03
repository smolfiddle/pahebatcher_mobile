import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import '../../domain/models/audio_variant.dart';
import 'network_providers.dart';

class AnimeDetailState {
  const AnimeDetailState({
    this.detail,
    this.audioAvailability,
    this.loadingInitial = false,
    this.loadingMore = false,
    this.error,
    this.ascending = true,
  });

  final AnimeDetail? detail;

  /// Audio exposed by the play page. The release feed can list only one audio
  /// even when the episode page publishes SUB and DUB.
  final Set<AudioVariant>? audioAvailability;
  final bool loadingInitial;
  final bool loadingMore;
  final AppException? error;
  final bool ascending;

  List<AudioVariant> get availableAudio {
    final feed = detail?.availableAudio;
    final probed = audioAvailability;
    if (feed == null && probed == null) return const [];
    final available = <AudioVariant>{...?feed, ...?probed}.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    return available;
  }

  List<AnimeRelease> get visibleReleases {
    final byNumber = <int, AnimeRelease>{};
    for (final release in [...?detail?.releases]) {
      final current = byNumber[release.number];
      if (current == null || release.audio.index < current.audio.index) {
        byNumber[release.number] = release;
      }
    }
    final releases = byNumber.values.toList();
    releases.sort((a, b) => a.number.compareTo(b.number));
    return ascending ? releases : releases.reversed.toList();
  }

  AnimeDetailState copyWith({
    AnimeDetail? detail,
    Set<AudioVariant>? audioAvailability,
    bool? loadingInitial,
    bool? loadingMore,
    AppException? error,
    bool clearError = false,
    bool? ascending,
  }) {
    return AnimeDetailState(
      detail: detail ?? this.detail,
      audioAvailability: audioAvailability ?? this.audioAvailability,
      loadingInitial: loadingInitial ?? this.loadingInitial,
      loadingMore: loadingMore ?? this.loadingMore,
      error: clearError ? null : (error ?? this.error),
      ascending: ascending ?? this.ascending,
    );
  }
}

class AnimeDetailController extends StateNotifier<AnimeDetailState> {
  AnimeDetailController(this._repository, this.sessionId, {this.titleHint})
    : super(const AnimeDetailState());

  final AnimePaheRepository _repository;
  final String sessionId;

  /// Real series title from search. The release API no longer returns an
  /// `anime` block, so this is what keeps SUB/DUB session discovery alive
  /// (P6.5 ARCH-02).
  final String? titleHint;

  CancelToken? _cancel;

  Future<void> loadInitial() async {
    if (state.loadingInitial) return;
    state = state.copyWith(loadingInitial: true, clearError: true);
    await _load(page: 1, initial: true);
  }

  Future<void> loadMore() async {
    final detail = state.detail;
    if (detail == null || !detail.hasMorePages) return;
    if (state.loadingMore || state.loadingInitial) return;
    state = state.copyWith(loadingMore: true);
    await _load(page: detail.currentPage + 1, initial: false);
  }

  Future<void> _load({required int page, required bool initial}) async {
    _cancel?.cancel();
    final token = CancelToken();
    _cancel = token;
    try {
      final next = await _repository
          .fetchAnime(
            sessionId,
            page: page,
            cancel: token,
            titleHint: titleHint,
          )
          .timeout(const Duration(seconds: 30));
      if (!mounted || token.isCancelled) return;
      final merged = initial || state.detail == null
          ? next
          : state.detail!.appendPage(next);
      // Reset the loading flags here: copyWith preserves the pre-load
      // `true` values, and loadMore gates on them, so a stale `true`
      // permanently blocks page 2 (30-release cap, fixed 2026-10-31).
      state = state.copyWith(
        detail: merged,
        clearError: true,
        loadingInitial: false,
        loadingMore: false,
      );
      if (initial && merged.releases.isNotEmpty) {
        await _probeAvailability(merged.releases, token);
      }
    } on TimeoutException {
      if (!mounted || token.isCancelled) return;
      state = state.copyWith(
        loadingInitial: false,
        loadingMore: false,
        error: const NetworkException('Episode list timed out'),
      );
    } on DioException catch (error) {
      if (!mounted || CancelToken.isCancel(error)) return;
      state = state.copyWith(
        loadingInitial: false,
        loadingMore: false,
        error: NetworkException('Episode list failed', cause: error),
      );
    } on AppException catch (error) {
      if (!mounted || token.isCancelled) return;
      state = state.copyWith(
        loadingInitial: false,
        loadingMore: false,
        error: error,
      );
    } catch (error) {
      if (!mounted || token.isCancelled) return;
      state = state.copyWith(
        loadingInitial: false,
        loadingMore: false,
        error: NetworkException('Episode list failed', cause: error),
      );
    }
  }

  void setAscending(bool ascending) {
    state = state.copyWith(ascending: ascending);
  }

  Future<void> _probeAvailability(
    List<AnimeRelease> releases,
    CancelToken token,
  ) async {
    // The release feed often lists only ONE language even when the play page
    // exposes both (live 2026-11-03: a feed of all-eng episodes whose play
    // page had jpn + eng). Probe one representative release per feed audio so
    // the header chips and the batch default know what the series really has.
    final targets = <AnimeRelease>[];
    final seen = <AudioVariant>{};
    for (final release in releases) {
      if (seen.add(release.audio)) targets.add(release);
    }
    final available = <AudioVariant>{...?state.audioAvailability};
    for (final release in targets) {
      try {
        final probed = await _repository
            .availableAudio(release, cancel: token)
            .timeout(const Duration(seconds: 20));
        available.addAll(probed);
      } on TimeoutException {
        // Optional probe; a slow play page must not hold the list.
      } on DioException {
        // Availability is optional; the release feed remains the fallback.
      } on AppException {
        // Same: do not fail episode browsing for a probe.
      }
      if (!mounted || token.isCancelled) return;
    }
    if (!mounted || token.isCancelled || available.isEmpty) return;
    state = state.copyWith(audioAvailability: available);
  }

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }
}

/// Family key carries the series title from search: the release API no
/// longer returns an `anime` block, so discovery needs the real title
/// (P6.5 ARCH-02).
typedef AnimeDetailKey = ({String sessionId, String? titleHint});

final animeDetailControllerProvider = StateNotifierProvider.autoDispose
    .family<AnimeDetailController, AnimeDetailState, AnimeDetailKey>((
      ref,
      key,
    ) {
      return AnimeDetailController(
        ref.watch(animePaheRepositoryProvider),
        key.sessionId,
        titleHint: key.titleHint,
      )..loadInitial();
    });
