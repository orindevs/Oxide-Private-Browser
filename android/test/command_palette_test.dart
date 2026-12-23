import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/command_palette.dart';
import 'package:oxide_browser/services/keyboard_shortcuts.dart';
import 'package:oxide_browser/widgets/command_palette_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

CommandTab _tab(
  String id,
  String title,
  CommandTabKind kind, {
  bool active = false,
  DateTime? lastActiveAt,
}) => CommandTab(
  id: id,
  title: title,
  url: 'https://$id.example/',
  displayHost: '$id.example',
  kind: kind,
  isActive: active,
  lastActiveAt: lastActiveAt,
);

const _standard = CommandContext(
  kind: CommandTabKind.standard,
  currentTabId: 'a',
  hasPage: true,
  canFindInPage: true,
);
const _private = CommandContext(
  kind: CommandTabKind.privateTab,
  currentTabId: 'p',
  hasPage: true,
  canFindInPage: true,
);

final _tabs = [
  _tab('a', 'Alpha News', CommandTabKind.standard, active: true),
  _tab('b', 'Beta Docs', CommandTabKind.standard),
  _tab('p', 'Private Secret', CommandTabKind.privateTab, active: true),
  _tab('o', 'Onion Secret', CommandTabKind.onion, active: true),
];

final _history = <Map<String, dynamic>>[
  {'url': 'https://news.example/story', 'title': 'News Story', 'at': 10},
  {'url': 'https://news.example/story', 'title': 'News Story Old', 'at': 1},
  {'url': 'https://hidden.onion/', 'title': 'Hidden', 'at': 99},
  {'url': 'file:///etc/passwd', 'title': 'File', 'at': 98},
];
final _bookmarks = <Map<String, dynamic>>[
  {'url': 'https://docs.example/', 'title': 'My Docs', 'at': 5},
];

List<CommandEntry> _results(
  String input, {
  CommandContext context = _standard,
}) => CommandPalette.resultsFor(
  input,
  context: context,
  tabs: _tabs,
  history: _history,
  bookmarks: _bookmarks,
);

void main() {
  group('parse', () {
    test('scopes, aliases, colon form and case', () {
      expect(CommandPalette.parse('@tabs news')!.scope, OmniboxScope.tabs);
      expect(CommandPalette.parse('@tabs news')!.query, 'news');
      expect(CommandPalette.parse('@tab')!.scope, OmniboxScope.tabs);
      expect(
        CommandPalette.parse('@Bookmarks: docs')!.scope,
        OmniboxScope.bookmarks,
      );
      expect(CommandPalette.parse('@history')!.isBare, isTrue);
      expect(
        CommandPalette.parse('@settings shield')!.scope,
        OmniboxScope.settings,
      );
      expect(CommandPalette.parse('  @tabs  a  b ')!.query, 'a  b');
    });

    test('glued or unknown @ text stays an ordinary search', () {
      expect(CommandPalette.parse('@tabsfoo'), isNull);
      expect(CommandPalette.parse('@someone'), isNull);
      expect(CommandPalette.parse('user@example.com'), isNull);
      expect(CommandPalette.parse('example.com/@handle'), isNull);
      expect(CommandPalette.isCommandInput('@someone'), isFalse);
      expect(CommandPalette.isCommandInput('news today'), isFalse);
    });

    test('partial scopes hint, full scopes do not', () {
      expect(CommandPalette.scopeHints('@').map((e) => e.title), [
        '@tabs',
        '@bookmarks',
        '@history',
        '@settings',
      ]);
      expect(CommandPalette.scopeHints('@t').single.completion, '@tabs ');
      expect(CommandPalette.scopeHints('@bo').single.title, '@bookmarks');
      expect(CommandPalette.scopeHints('@tabs'), isEmpty);
      expect(CommandPalette.scopeHints('@tabs news'), isEmpty);
      expect(CommandPalette.isCommandInput('@'), isTrue);
      expect(CommandPalette.isCommandInput('>new'), isTrue);
      expect(CommandPalette.actionQuery('> new tab'), 'new tab');
      expect(CommandPalette.actionQuery('@tabs'), isNull);
    });
  });

  group('@tabs', () {
    test('same kind only, active first', () {
      final r = _results('@tabs');
      expect(r.map((e) => e.tabId), ['a', 'b']);
      expect(r.first.isCurrentTab, isTrue);
      final priv = _results('@tabs', context: _private);
      expect(priv.map((e) => e.tabId), ['p']);
      expect(priv.single.title, 'Private Secret');
    });

    test('query filters by title and host', () {
      expect(_results('@tabs beta').single.tabId, 'b');
      expect(_results('@tabs b.example').single.tabId, 'b');
      expect(_results('@tabs secret'), isEmpty);
    });
  });

  group('@bookmarks / @history privacy', () {
    test('standard rows, deduped, onion and non-http excluded', () {
      final h = _results('@history');
      expect(h, hasLength(1));
      expect(h.single.title, 'News Story');
      expect(_results('@bookmarks docs').single.url, 'https://docs.example/');
      expect(_results('@history hidden'), isEmpty);
    });

    test('nothing leaks into private or onion contexts', () {
      for (final kind in [CommandTabKind.privateTab, CommandTabKind.onion]) {
        final ctx = CommandContext(kind: kind, currentTabId: 'x');
        expect(_results('@history news', context: ctx), isEmpty);
        expect(_results('@bookmarks', context: ctx), isEmpty);
        expect(
          CommandPalette.scopeNotice(OmniboxScope.history, kind),
          contains('not shown'),
        );
      }
      expect(
        CommandPalette.scopeNotice(
          OmniboxScope.history,
          CommandTabKind.standard,
        ),
        isNull,
      );
    });
  });

  group('@settings', () {
    test('compact catalog with prefilled queries', () {
      final all = _results('@settings');
      expect(all.length, lessThanOrEqualTo(24));
      expect(all.every((e) => (e.settingsQuery ?? '').isNotEmpty), isTrue);
      expect(_results('@settings shields').first.title, 'Oxide Shields');
      expect(
        _results('@settings dns').map((e) => e.title),
        contains('Use encrypted DNS (DNS over HTTPS)'),
      );
      // Settings are safe in every tab kind.
      expect(_results('@settings tor', context: _private), isNotEmpty);
    });
  });

  group('actions and plain palette text', () {
    test('context gating: no private history/bookmark rows', () {
      final ids = _results('>').map((e) => e.actionId).toSet();
      expect(ids, containsAll(['new-tab', 'reload', 'find-in-page']));
      expect(ids, containsAll(['history', 'bookmarks', 'toggle-bookmark']));

      final priv = _results('>', context: _private).map((e) => e.actionId);
      expect(priv, isNot(contains('history')));
      expect(priv, isNot(contains('bookmarks')));
      expect(priv, isNot(contains('toggle-bookmark')));
      expect(priv, contains('new-tor-tab'));

      const home = CommandContext(kind: CommandTabKind.standard);
      final homeIds = _results('>', context: home).map((e) => e.actionId);
      expect(homeIds, isNot(contains('reload')));
      expect(homeIds, isNot(contains('close-tab')));
    });

    test('> filters actions only', () {
      final r = _results('>private');
      expect(r.single.actionId, 'new-private-tab');
      expect(r.every((e) => e.kind == CommandEntryKind.action), isTrue);
    });

    test('bare palette is compact; typed text mixes local sources', () {
      final bare = _results('');
      expect(bare.first.kind, CommandEntryKind.action);
      expect(
        bare.where(
          (e) =>
              e.kind == CommandEntryKind.history ||
              e.kind == CommandEntryKind.bookmark,
        ),
        isEmpty,
      );
      final mixed = _results('news');
      expect(mixed.map((e) => e.kind), contains(CommandEntryKind.tab));
      expect(mixed.map((e) => e.kind), contains(CommandEntryKind.history));
      // Token-AND: both words must match somewhere.
      expect(_results('news story').single.kind, CommandEntryKind.history);
      expect(_results('news zzz'), isEmpty);
    });

    test('omnibox cap is honoured', () {
      final r = CommandPalette.resultsFor(
        '',
        context: _standard,
        tabs: _tabs,
        maxResults: CommandPalette.omniboxMaxResults,
      );
      expect(r, hasLength(CommandPalette.omniboxMaxResults));
    });
  });

  group('keyboard shortcut', () {
    test('Ctrl/Cmd+K opens the palette, nothing else changes', () {
      expect(
        browserKeyAction('K', ctrl: true, shift: false),
        BrowserKeyAction.commandPalette,
      );
      expect(
        browserKeyAction('k', ctrl: false, shift: false, meta: true),
        BrowserKeyAction.commandPalette,
      );
      expect(browserKeyAction('K', ctrl: true, shift: true), isNull);
      expect(
        browserKeyAction('T', ctrl: false, shift: false, meta: true),
        isNull,
      );
      expect(
        browserKeyAction('T', ctrl: true, shift: false),
        BrowserKeyAction.newTab,
      );
    });
  });

  group('sheet widget', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<void> pumpPalette(
      WidgetTester tester, {
      required CommandTabKind kind,
      required ValueChanged<String?> onOpenSettings,
      String initialQuery = '',
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showCommandPalette(
                    context,
                    initialQuery: initialQuery,
                    host: CommandPaletteHost(
                      kind: kind,
                      currentTabId: null,
                      hasPage: false,
                      isBookmarked: false,
                      onOpenUrl: (_) {},
                      onOpenSettings: onOpenSettings,
                      onOpenTabGrid: () {},
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('@settings row opens Settings with its query', (tester) async {
      String? opened;
      await pumpPalette(
        tester,
        kind: CommandTabKind.standard,
        onOpenSettings: (q) => opened = q,
        initialQuery: '@settings shields',
      );
      expect(find.text('Oxide Shields'), findsOneWidget);
      await tester.tap(find.text('Oxide Shields'));
      await tester.pumpAndSettle();
      expect(opened, 'Oxide Shields');
    });

    testWidgets('@history in a private tab shows the privacy notice', (
      tester,
    ) async {
      await pumpPalette(
        tester,
        kind: CommandTabKind.privateTab,
        onOpenSettings: (_) {},
        initialQuery: '@history',
      );
      expect(find.textContaining('not shown in Private tabs'), findsOneWidget);
    });

    testWidgets('typing filters actions; Enter runs the top row', (
      tester,
    ) async {
      var settingsOpened = false;
      await pumpPalette(
        tester,
        kind: CommandTabKind.standard,
        onOpenSettings: (_) => settingsOpened = true,
      );
      await tester.enterText(find.byType(TextField), '>settings');
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsWidgets);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(settingsOpened, isTrue);
    });
  });
}
