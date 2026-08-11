// Verifies the shadow calls are observational: results are byte-for-byte what
// they were before, and nothing throws when the index is unbuilt.
import 'package:fluffychat/di/global/get_it_initializer.dart';
import 'package:fluffychat/domain/model/contact/contact.dart';
import 'package:fluffychat/domain/model/extensions/contact/contact_extension.dart';
import 'package:fluffychat/utils/search/indexing/search_index_service.dart';
import 'package:fluffychat/utils/search/indexing/search_shadow_comparator.dart';
import 'package:fluffychat/utils/search/search_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() {
    getIt.registerSingleton(const SearchEngine());
    final service = SearchIndexService();
    getIt.registerSingleton(service);
    getIt.registerSingleton(SearchShadowComparator(service: service));
  });

  tearDownAll(() => getIt.reset());

  final contacts = [
    const Contact(id: 'c1', displayName: 'Alexandre Paresy'),
    const Contact(id: 'c2', displayName: 'Équipe Produit'),
  ];

  test('searchContacts returns engine results unchanged', () {
    final results = contacts.searchContacts('Alexandre').toList();

    expect(results.map((c) => c.id), ['c1']);
  });

  test('searchContacts still folds diacritics via SearchEngine', () {
    final results = contacts.searchContacts('equipe').toList();

    expect(results.map((c) => c.id), ['c2']);
  });

  test('an unbuilt index does not break the search path', () {
    expect(() => contacts.searchContacts('anything').toList(), returnsNormally);
  });
}
