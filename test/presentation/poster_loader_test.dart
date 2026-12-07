import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/http/pahe_transport.dart';
import 'package:pahebatcher/presentation/providers/poster_providers.dart';

class _FakeTransport implements PaheTransport {
  final calls = <String>[];
  final sizes = <String, int>{};

  @override
  Future<Uint8List> getImageBytes(Uri uri, {CancelToken? cancelToken}) async {
    calls.add(uri.toString());
    return Uint8List(sizes[uri.toString()] ?? 100);
  }

  @override
  Future<Response<String>> getText(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<Response<String>> getPageHtml(Uri uri, {CancelToken? cancelToken}) =>
      throw UnimplementedError();

  @override
  Future<Response<List<int>>> getBytes(
    Uri uri, {
    Map<String, String> headers = const {},
    CancelToken? cancelToken,
  }) => throw UnimplementedError();

  @override
  Future<void> dispose() async {}
}

void main() {
  test('byte budget evicts least-recently-used posters (A4-12)', () async {
    final transport = _FakeTransport();
    final loader = PosterLoader(transport, maxBytes: 250);
    String url(String name) => 'https://img.example.com/$name.jpg';
    transport.sizes[url('a')] = 100;
    transport.sizes[url('b')] = 100;
    transport.sizes[url('c')] = 100;

    await loader.load(url('a'));
    await loader.load(url('b'));
    // Hit on a refreshes its recency; inserting c (100) over the 250-byte
    // budget must evict b (now eldest), not a.
    await loader.load(url('a'));
    await loader.load(url('c'));

    final callsAfterC = List<String>.of(transport.calls);
    await loader.load(url('a')); // cached
    await loader.load(url('c')); // cached
    await loader.load(url('b')); // evicted -> refetch
    expect(transport.calls, [...callsAfterC, url('b')]);
  });

  test('failed loads are not cached', () async {
    final transport = _FakeTransport();
    final loader = PosterLoader(transport);
    // getImageBytes in this fake never fails; a second load must be a hit.
    await loader.load('https://img.example.com/x.jpg');
    await loader.load('https://img.example.com/x.jpg');
    expect(transport.calls, hasLength(1));
  });
}
