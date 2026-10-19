import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import 'network_providers.dart';

class AnimeDetailState {
  const AnimeDetailState({
    this.detail,
    this.loadingInitial = false,
    this.loadingMore = false,
    this.error,
    this.ascending = false,
  });

  final AnimeDetail? detail;
  final bool loadingInitial;
  final bool loadingMore;
  final AppException? error;
  final bool ascending;

  List<AnimeRelease> get visibleReleases {
    final releases = [...?detail?.releases];
    releases.sort((a, b) {
      final byNumber = a.number.compareTo(b.number);
      if (byNumber != 0) return byNumber;
      return a.audio.index.compareTo(b.audio.index);
    });
    return ascending ? releases : releases.reversed.toList();
  }

  AnimeDetailState copyWith({
    AnimeDetail? detail,
    bool? loadingInitial,
    bool? loadingMore,
    AppException? error,
    bool clearError = false,
    bool? ascending,
  }) {
    return AnimeDetailState(
      detail: detail ?? this.detail,
      loadingInitial: loadingInitial ?? this.loadingInitial,
      loadingMore: loadingMore ?? this.loadingMore,
      error: clearError ? null : (error ?? this.error),
      ascending: ascending ?? this.ascending,
    );
  }
}

class AnimeDetailController extends StateNotifier<AnimeDetailState> {
  AnimeDetailController(this._repository, this.sessionId)
    : super(const AnimeDetailState());

  final AnimePaheRepository _repository;
  final String sessionId;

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
      final next = await _repository.fetchAnime(
        sessionId,
        page: page,
        cancel: token,
      );
      if (!mounted || token.isCancelled) return;
      final merged = initial || state.detail == null
          ? next
          : state.detail!.appendPage(next);
      state = AnimeDetailState(
        detail: merged,
        ascending: state.ascending,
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
    }
  }

  void setAscending(bool ascending) {
    state = state.copyWith(ascending: ascending);
  }

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }
}

final animeDetailControllerProvider = StateNotifierProvider.autoDispose
    .family<AnimeDetailController, AnimeDetailState, String>((ref, sessionId) {
      return AnimeDetailController(
        ref.watch(animePaheRepositoryProvider),
        sessionId,
      )..loadInitial();
    });
