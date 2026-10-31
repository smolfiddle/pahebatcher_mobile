import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/animepahe_repository.dart';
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
    this.debounce = const Duration(milliseconds: 300),
  }) : super(const SearchState());

  final AnimePaheRepository _repository;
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
    state = SearchState(query: query, loading: true);

    try {
      final results = await _repository.search(query, cancel: token);
      if (!mounted || token.isCancelled) return;
      state = SearchState(query: query, results: results);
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

final searchControllerProvider =
    StateNotifierProvider.autoDispose<SearchQueryController, SearchState>((ref) {
      return SearchQueryController(ref.watch(animePaheRepositoryProvider));
    });
