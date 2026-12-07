import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/animepahe_repository.dart';
import 'package:pahebatcher/domain/errors.dart';
import 'package:pahebatcher/domain/models/anime.dart';
import 'package:pahebatcher/domain/models/audio_variant.dart';
import 'package:pahebatcher/domain/models/stream_info.dart';
import 'package:pahebatcher/presentation/providers/search_providers.dart';

class FakeAnimePaheRepository implements AnimePaheRepository {
  final List<String> searchCalls = [];
  List<Anime> results = const [];
  Object? searchError;
  Completer<void>? gate;

  @override
  Future<List<Anime>> search(String query, {CancelToken? cancel}) async {
    searchCalls.add(query);
    final error = searchError;
    if (error != null) throw error;
    await gate?.future;
    return results;
  }

  @override
  Future<AnimeDetail> fetchAnime(
    String sessionId, {
    int page = 1,
    CancelToken? cancel,
    String? titleHint,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<StreamInfo> resolveStream(
    AnimeRelease release, {
    int quality = 1080,
    CancelToken? cancel,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<Set<AudioVariant>> availableAudio(
    AnimeRelease release, {
    CancelToken? cancel,
  }) async {
    return {release.audio};
  }
}

void main() {
  late FakeAnimePaheRepository repository;

  setUp(() {
    repository = FakeAnimePaheRepository();
  });

  SearchQueryController build() => SearchQueryController(
    repository,
    debounce: const Duration(milliseconds: 20),
  );

  test('debounces rapid query changes to the last one', () async {
    final controller = build();

    controller.onQueryChanged('n');
    controller.onQueryChanged('na');
    controller.onQueryChanged('naruto');

    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(repository.searchCalls, ['naruto']);
    expect(controller.state.results, isEmpty);

    controller.dispose();
  });

  test('previous results stay visible while the next search loads', () async {
    Anime anime(String title) => Anime(
      sessionId: title,
      title: title,
      pageUrl: Uri.parse('https://animepahe.pw/anime/$title'),
    );
    repository.results = [anime('Naruto')];
    final controller = build();

    controller.onQueryChanged('naruto');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(controller.state.results, hasLength(1));

    final gate = Completer<void>();
    repository.gate = gate;
    repository.results = [anime('Bleach')];
    controller.onQueryChanged('bleach');
    await Future<void>.delayed(const Duration(milliseconds: 60));

    // Swarm D3-03: stale-while-revalidate — old grid stays under the
    // loading bar instead of flashing to a full-screen spinner.
    expect(controller.state.loading, isTrue);
    expect(controller.state.results, hasLength(1));
    expect(controller.state.results!.single.title, 'Naruto');

    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.state.results!.single.title, 'Bleach');
    expect(controller.state.loading, isFalse);

    controller.dispose();
  });

  test('clearing the query resets state without a call', () async {
    final controller = build();

    controller.onQueryChanged('naruto');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(repository.searchCalls, hasLength(1));

    controller.onQueryChanged('   ');
    expect(controller.state.isIdle, isTrue);

    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(repository.searchCalls, hasLength(1));

    controller.dispose();
  });

  test('maps errors into state and retry re-runs the query', () async {
    repository.searchError = const ChallengeRequiredException();
    final controller = build();

    controller.onQueryChanged('naruto');
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(controller.state.error, isA<ChallengeRequiredException>());
    expect(controller.state.loading, isFalse);

    await controller.retry();
    expect(repository.searchCalls, ['naruto', 'naruto']);

    controller.dispose();
  });

  test(
    'state tracks the latest query through debounce and completion',
    () async {
      final controller = build();

      controller.onQueryChanged('first');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.state.query, 'first');
      expect(controller.state.results, isEmpty);

      controller.onQueryChanged('second');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.state.query, 'second');
      expect(controller.state.results, isEmpty);

      controller.dispose();
    },
  );
}
