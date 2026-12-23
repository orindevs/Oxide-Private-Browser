import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/reading_item.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('saveable URL gate rejects onion and non-web schemes', () {
    expect(ReadingItem.isSaveableUrl('https://example.com/a'), isTrue);
    expect(ReadingItem.isSaveableUrl('http://example.com'), isTrue);
    expect(ReadingItem.isSaveableUrl('https://x.onion/'), isFalse);
    expect(ReadingItem.isSaveableUrl('oxide://newtab'), isFalse);
    expect(ReadingItem.isSaveableUrl('not a url'), isFalse);
  });

  test('store round-trip, dedupe, mark read, remove', () async {
    expect(
      await DataStore.addReadingItem(url: 'https://example.com/a', title: 'A'),
      isTrue,
    );
    // Duplicate while unread is refused.
    expect(
      await DataStore.addReadingItem(
        url: 'https://example.com/a',
        title: 'A again',
      ),
      isFalse,
    );
    expect(
      await DataStore.addReadingItem(url: 'https://x.onion/', title: 'O'),
      isFalse,
    );

    var items = await DataStore.readingList();
    expect(items.length, 1);
    expect(items.single.title, 'A');
    expect(items.single.isRead, isFalse);
    expect(items.single.host, 'example.com');

    expect(
      await DataStore.markReadingItemRead('https://example.com/a'),
      isTrue,
    );
    items = await DataStore.readingList();
    expect(items.single.isRead, isTrue);

    // Re-saving a read item makes it unread again.
    expect(
      await DataStore.addReadingItem(url: 'https://example.com/a', title: 'A'),
      isTrue,
    );
    items = await DataStore.readingList();
    expect(items.single.isRead, isFalse);

    expect(await DataStore.removeReadingItem('https://example.com/a'), isTrue);
    expect(await DataStore.readingList(), isEmpty);
  });

  test('tryFromJson rejects hostile rows and caps article text', () {
    expect(ReadingItem.tryFromJson({'url': 'javascript:alert(1)'}), isNull);
    final item = ReadingItem.tryFromJson({
      'url': 'https://example.com',
      'title': 'T',
      'at': '123',
      'article': 'x' * (ReadingItem.maxArticleChars + 1),
    });
    expect(item, isNotNull);
    expect(item!.savedAt, 123);
    expect(item.articleJson, isNull);
  });

  test('offline article attaches after save and survives re-save', () async {
    const url = 'https://example.com/story';
    const article =
        '{"title":"Story","byline":"","host":"example.com",'
        '"blocks":[{"t":"p","x":"Body text for offline reading."}]}';
    expect(await DataStore.addReadingItem(url: url, title: 'Story'), isTrue);
    expect((await DataStore.readingList()).single.articleJson, isNull);

    // Extraction finishing after the save attaches the offline copy.
    expect(await DataStore.attachReadingArticle(url, article), isTrue);
    // Same copy again: no change. Unknown/oversized/onion: refused.
    expect(await DataStore.attachReadingArticle(url, article), isFalse);
    expect(
      await DataStore.attachReadingArticle('https://example.com/no', article),
      isFalse,
    );
    expect(
      await DataStore.attachReadingArticle(
        url,
        'x' * (ReadingItem.maxArticleChars + 1),
      ),
      isFalse,
    );
    expect(
      await DataStore.attachReadingArticle('https://x.onion/', article),
      isFalse,
    );
    var item = (await DataStore.readingList()).single;
    expect(item.articleJson, article);
    expect(
      ReaderArticle.fromJson(item.articleJson!)!.blocks.single.text,
      'Body text for offline reading.',
    );

    // Duplicate unread save with a fresher copy refreshes it.
    const fresher =
        '{"title":"Story","byline":"","host":"example.com",'
        '"blocks":[{"t":"p","x":"Updated body."}]}';
    expect(
      await DataStore.addReadingItem(
        url: url,
        title: 'Story',
        articleJson: fresher,
      ),
      isTrue,
    );
    expect((await DataStore.readingList()).single.articleJson, fresher);

    // Re-saving a read item without a copy keeps the offline article.
    expect(await DataStore.markReadingItemRead(url), isTrue);
    expect(await DataStore.addReadingItem(url: url, title: 'Story'), isTrue);
    item = (await DataStore.readingList()).single;
    expect(item.isRead, isFalse);
    expect(item.articleJson, fresher);
  });

  test('article encode round-trips and respects the size cap', () {
    final article = ReaderArticle(
      title: 'Title',
      byline: 'Byline',
      host: 'example.com',
      blocks: [
        const ReaderBlock('h', 'Heading'),
        for (var i = 0; i < 50; i++)
          ReaderBlock('p', 'Paragraph $i ${'word ' * 40}'),
      ],
    );
    final full = article.encode(maxChars: ReadingItem.maxArticleChars)!;
    final back = ReaderArticle.fromJson(full)!;
    expect(back.title, 'Title');
    expect(back.blocks.length, 51);
    expect(back.blocks.first.kind, 'h');

    // Over the cap: trailing blocks drop, result still parses and fits.
    final capped = article.encode(maxChars: 2000)!;
    expect(capped.length, lessThanOrEqualTo(2000));
    final cappedBack = ReaderArticle.fromJson(capped)!;
    expect(cappedBack.blocks.length, lessThan(51));
    expect(cappedBack.blocks.first.text, 'Heading');

    // One oversized block truncates instead of saving nothing.
    final huge = ReaderArticle(
      title: 'T',
      byline: '',
      host: 'example.com',
      blocks: [ReaderBlock('p', 'x' * 50000)],
    );
    final truncated = huge.encode(maxChars: 1000)!;
    expect(truncated.length, lessThanOrEqualTo(1000));
    expect(
      ReaderArticle.fromJson(truncated)!.blocks.single.text.length,
      greaterThan(100),
    );
  });
}
