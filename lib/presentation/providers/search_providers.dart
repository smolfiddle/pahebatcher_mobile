import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
import '../../data/repositories/recent_search_repository.dart';
import '../../domain/errors.dart';
import '../../domain/models/anime.dart';
import 'network_providers.dart';

class SearchState {
  const SearchState({
    this.query = '',
    this.results,
    this.error,
    this.loading = false,
  });

  final String query;
  final List<Anime>? results;
  final AppException? error;
  final bool loading;

  bool get isIdle => query.isEmpty && results == null && !loading;
}

class SearchQueryController extends StateNotifier<SearchState> {
  SearchQueryController(
    this._repository, {
    this.onSearched,
    this.debounce = const Duration(milliseconds: 300),
  }) : super(const SearchState());

  final AnimePaheRepository _repository;
  final void Function(String query)? onSearched;
  final Duration debounce;

  Timer? _timer;
  CancelToken? _cancel;

  void onQueryChanged(String raw) {
    _timer?.cancel();
    final query = raw.trim();
    if (query.isEmpty) {
      _cancel?.cancel();
      state = const SearchState();
      return;
    }
    if (query == state.query && state.results != null) return;
    _timer = Timer(debounce, () => _run(query));
  }

  Future<void> retry() {
    final query = state.query;
    if (query.isEmpty) return Future.value();
    return _run(query);
  }

  Future<void> _run(String query) async {
    _cancel?.cancel();
    final token = CancelToken();
    _cancel = token;
    // Stale-while-revalidate (swarm D3-03): keep the previous results on
    // screen under the thin loading bar instead of flashing to a spinner
    // grid-empty on every debounced keystroke settle.
    state = SearchState(query: query, results: state.results, loading: true);

    try {
      final results = await _repository.search(query, cancel: token);
      if (!mounted || token.isCancelled) return;
      state = SearchState(query: query, results: results);
      if (results.isNotEmpty) onSearched?.call(query);
    } on DioException catch (error) {
      if (!mounted || CancelToken.isCancel(error)) return;
      state = SearchState(
        query: query,
        error: NetworkException('Search failed', cause: error),
      );
    } on AppException catch (error) {
      if (!mounted || token.isCancelled) return;
      state = SearchState(query: query, error: error);
    } catch (error) {
      // Align with the detail controller's catch-all (P6.5 ARCH-15): an
      // unexpected throw must not escape the StateNotifier.
      if (!mounted || token.isCancelled) return;
      state = SearchState(
        query: query,
        error: NetworkException('Search failed', cause: error),
      );
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cancel?.cancel();
    super.dispose();
  }
}

final recentSearchRepositoryProvider = Provider<RecentSearchRepository>(
  (ref) => RecentSearchRepository(),
);

class RecentSearchesController extends StateNotifier<List<String>> {
  RecentSearchesController(this._repository) : super(const []) {
    _load();
  }

  final RecentSearchRepository _repository;

  Future<void> _load() async {
    final values = await _repository.load();
    if (mounted) state = values;
  }

  Future<void> record(String query) async {
    final values = await _repository.add(query);
    if (mounted) state = values;
  }

  Future<void> remove(String query) async {
    final values = await _repository.remove(query);
    if (mounted) state = values;
  }

  Future<void> clear() async {
    await _repository.clear();
    if (mounted) state = const [];
  }
}

final recentSearchesProvider =
    StateNotifierProvider<RecentSearchesController, List<String>>((ref) {
      return RecentSearchesController(
        ref.watch(recentSearchRepositoryProvider),
      );
    });

final searchControllerProvider =
    StateNotifierProvider.autoDispose<SearchQueryController, SearchState>((
      ref,
    ) {
      return SearchQueryController(
        ref.watch(animePaheRepositoryProvider),
        onSearched: (query) {
          ref.read(recentSearchesProvider.notifier).record(query);
        },
      );
    });
