import 'package:flutter_test/flutter_test.dart';
import 'package:pahebatcher/data/repositories/recent_search_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('stores newest searches first without case duplicates', () async {
    const repository = RecentSearchRepository();
    await repository.add('Naruto');
    await repository.add('One Piece');
    final values = await repository.add('  naruto  ');

    expect(values, ['naruto', 'One Piece']);
    expect(await repository.load(), ['naruto', 'One Piece']);
  });

  test('keeps at most eight searches and can clear them', () async {
    const repository = RecentSearchRepository();
    for (var i = 0; i < 10; i++) {
      await repository.add('query $i');
    }

    final values = await repository.load();
    expect(values, hasLength(8));
    expect(values.first, 'query 9');
    expect(values.last, 'query 2');

    await repository.clear();
    expect(await repository.load(), isEmpty);
  });

  test('removes one search without disturbing the rest', () async {
    const repository = RecentSearchRepository();
    await repository.add('Naruto');
    await repository.add('Bleach');

    final values = await repository.remove('naruto');

    expect(values, ['Bleach']);
  });
}
