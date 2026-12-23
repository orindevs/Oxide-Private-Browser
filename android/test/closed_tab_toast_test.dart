import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';

TabModel tab({
  String title = 'Example Domain',
  String url = 'https://example.com/path?secret=1',
  String displayHost = 'example.com',
  TabKind kind = TabKind.standard,
}) => TabModel(
  id: 'tab-1',
  title: title,
  url: url,
  displayHost: displayHost,
  kind: kind,
);

void main() {
  group('closedTabToastMessage', () {
    test('names a standard tab by its title', () {
      expect(closedTabToastMessage(tab()), 'Closed Example Domain');
    });

    test('falls back to the host without leaking path or query', () {
      expect(closedTabToastMessage(tab(title: '  \n ')), 'Closed example.com');
      expect(
        closedTabToastMessage(
          tab(title: 'https://example.com/private?token=secret'),
        ),
        'Closed example.com',
      );
    });

    test('names a blank new tab plainly', () {
      expect(
        closedTabToastMessage(TabModel.newTab(id: 'new')),
        'Closed New Tab',
      );
    });

    test('collapses whitespace and truncates long names with an ellipsis', () {
      final message = closedTabToastMessage(
        tab(title: '  A very\nlong   page title that keeps going and going  '),
      );

      expect(message, 'Closed A very long page title that keeps going…');
      expect(message.length, lessThanOrEqualTo('Closed '.length + 42));
    });

    test('truncation does not split an emoji', () {
      final message = closedTabToastMessage(tab(title: '😀' * 50));

      expect(message, 'Closed ${'😀' * 41}…');
    });

    test('private and onion tabs stay generic with no title or host leak', () {
      for (final kind in [TabKind.privateTab, TabKind.onion]) {
        final message = closedTabToastMessage(
          tab(
            title: 'Secret page',
            url: 'https://secret.example/path',
            displayHost: 'secret.example',
            kind: kind,
          ),
        );

        expect(message, 'Tab closed');
        expect(message, isNot(contains('Secret')));
        expect(message, isNot(contains('secret.example')));
      }
    });
  });
}
