import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/settings_provider.dart';
import '../state/tor_provider.dart';

import '../services/bergamot_translator.dart';
import '../services/translate_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Translation settings. Google Translate is on by default (owner
/// decision): page text is sent to Google only when the user
/// taps Translate, and it is never offered in private or Tor tabs. The
/// Mozilla Bergamot packs below are the private choice — opt-in download
/// only, page text never leaves the phone. Grouped under Data & Transfer.
class TranslationSettingsScreen extends ConsumerStatefulWidget {
  const TranslationSettingsScreen({super.key, this.manager});

  /// Injectable for tests; defaults to a real [BergamotModelManager].
  final BergamotModelManager? manager;
  @override
  ConsumerState<TranslationSettingsScreen> createState() =>
      _TranslationSettingsScreenState();
}

class _TranslationSettingsScreenState
    extends ConsumerState<TranslationSettingsScreen> {
  late final _manager = widget.manager ?? BergamotModelManager();
  Set<String> _installed = {};

  /// In-flight downloads by pair: several packs may download at once, each
  /// with its own progress and cancel token.
  final _progress = <String, BergamotDownloadProgress>{};
  final _tokens = <String, BergamotCancelToken>{};

  @override
  void initState() {
    super.initState();
    _manager.installed().then((s) {
      if (mounted) setState(() => _installed = s);
    });
  }

  Future<void> _download(String from, String to) async {
    // Packs download directly, outside Tor: refuse while Tor is on so
    // the real IP is not revealed to the download server.
    if (ref.read(torProvider).phase != TorPhase.off) {
      OxideToast.show(
        context,
        'Tor is on. Turn it off to download a language pack.'.tr,
      );
      return;
    }
    final pair = bergamotPair(from, to);
    if (_tokens.containsKey(pair)) return;
    final token = BergamotCancelToken();
    setState(() {
      _tokens[pair] = token;
      _progress[pair] = BergamotDownloadProgress(
        pair: pair,
        bytesDone: 0,
        totalBytes: 0,
      );
    });
    try {
      // Catalog is cached for the session inside the manager, so repeat
      // downloads don't refetch it.
      final catalog = await _manager.catalog();
      final pack = catalog.where((p) => p.id == pair).firstOrNull;
      if (pack == null) {
        throw StateError('No language pack for $pair yet.');
      }
      await _manager.download(
        pack,
        cancelToken: token,
        onProgress: (progress) {
          if (mounted) setState(() => _progress[pair] = progress);
        },
      );
      _installed = await _manager.installed();
      if (mounted) {
        OxideToast.show(
          context,
          '${bergamotLanguageName(from)} → ${bergamotLanguageName(to)} pack downloaded.',
        );
      }
    } on BergamotDownloadCancelled {
      if (mounted) {
        OxideToast.show(
          context,
          'Download cancelled. Partial files are kept — tap Download to resume.',
        );
      }
    } catch (e) {
      if (mounted)
        OxideToast.show(
          context,
          'Download failed. Check your connection and try again.',
        );
    } finally {
      _tokens.remove(pair);
      _progress.remove(pair);
      if (mounted) setState(() {});
    }
  }

  Future<void> _delete(String pair) async {
    await _manager.delete(pair);
    _installed = await _manager.installed();
    if (mounted) setState(() {});
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Translation',
      subtitle:
          'Google Translate is on by default for standard tabs. '
          'Privacy warning: when you tap Translate, the page text is sent '
          'to Google, which can see it and your IP address. It is never '
          'offered in private or Tor tabs. For private translation, use '
          'the offline language packs below — pages are translated on '
          'this phone and never sent to a server. Do not download packs '
          'while Tor is on.',
      children: [
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'Private choice: offline translation is built into the app '
                'and works fully offline — page text never leaves '
                'this phone. Packs are about 22–37 MB per direction and '
                'download only when you tap. With Google Translate off, '
                'Translate page in the page menu uses these packs. '
                'Show original restores the page text.',
                style: OxideTypography.settingSubtitle,
              ),
            ),
          ],
        ),
        const GroupLabel('Online translation'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Google Translate',
              subtitle:
                  'On by default. Foreign pages offer one-tap translation '
                  'into your preferred language. Privacy warning: page '
                  'text is sent to Google, which can see it and your IP '
                  'address, only when you tap Translate — nothing is sent '
                  'just to show the offer. '
                  'Never offered in private or Tor tabs. '
                  'Turn this off to use only the offline '
                  'language packs below, the private choice: they never '
                  'send page text anywhere.',
              iconName: 'languages',
              value: ref.watch(settingsProvider).googleTranslateEnabled,
              onChanged: (v) async {
                if (!v) {
                  ref
                      .read(settingsProvider.notifier)
                      .setGoogleTranslateEnabled(false);
                  return;
                }
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    backgroundColor: OxideColors.surfaceElevated,
                    shape: oxideDialogShape,
                    title: Text(
                      'Send page text to Google?'.tr,
                      style: OxideTypography.screenHeader,
                    ),
                    content: Text(
                      'Google Translate is an online service. When you choose it, the text of the page you translate is sent to Google, which can see it and your IP address. It is never offered in private or Tor tabs. Offline language packs never send page text anywhere.'
                          .tr,
                      style: OxideTypography.settingSubtitle,
                    ),
                    actions: [
                      dialogCancelButton(ctx),
                      dialogActionButton(
                        'Enable Google Translate',
                        () => Navigator.pop(ctx, true),
                      ),
                    ],
                  ),
                );
                if (ok == true && mounted) {
                  ref
                      .read(settingsProvider.notifier)
                      .setGoogleTranslateEnabled(true);
                }
              },
            ),
            if (ref.watch(settingsProvider).googleTranslateEnabled) ...[
              const DividerLine(),
              ActionRow(
                title: 'Translate into',
                subtitle: _targetSubtitle(),
                iconName: 'languages',
                onTap: _pickTargetLanguage,
              ),
            ],
          ],
        ),
        const GroupLabel('Offline packs — private choice'),
        CardBlock(
          children: [
            for (final (i, lang)
                in bergamotLanguages.where((l) => l.code != 'en').indexed) ...[
              if (i > 0) const DividerLine(),
              _row(lang),
            ],
          ],
        ),
      ],
    );
  }

  String _deviceLanguage() => preferredTranslateLanguage(
    deviceLocales: WidgetsBinding.instance.platformDispatcher.locales.map(
      (locale) => locale.toLanguageTag(),
    ),
  );

  String _targetSubtitle() {
    final saved = ref.read(settingsProvider).translateTargetLanguage;
    if (saved.isEmpty) {
      return 'Device language (${translateLanguageName(_deviceLanguage())})';
    }
    return translateLanguageName(saved);
  }

  Future<void> _pickTargetLanguage() async {
    final current = ref.read(settingsProvider).translateTargetLanguage;
    final device = _deviceLanguage();
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Translate into'.tr, style: OxideTypography.screenHeader),
        content: SizedBox(
          width: double.maxFinite,
          height: 440,
          child: ListView(
            children: [
              SelectRow<String>(
                title: 'Device language',
                subtitle: translateLanguageName(device),
                value: '',
                groupValue: current,
                onChanged: (v) => Navigator.pop(ctx, v),
              ),
              for (final language in translateLanguages)
                SelectRow<String>(
                  title: language.name,
                  value: language.code,
                  groupValue: current,
                  onChanged: (v) => Navigator.pop(ctx, v),
                ),
            ],
          ),
        ),
        actions: [dialogCancelButton(ctx)],
      ),
    );
    if (choice == null || !mounted) return;
    ref.read(settingsProvider.notifier).setTranslateTargetLanguage(choice);
    setState(() {});
  }

  Widget _row(BergamotLanguage lang) {
    final toEn = bergamotPair(lang.code, 'en');
    final fromEn = bergamotPair('en', lang.code);

    Widget direction(String label, String pair, String from, String to) {
      final progress = _progress[pair];
      if (progress != null) {
        final fraction = progress.fraction;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(label, style: OxideTypography.settingSubtitle),
                  ),
                  TextButton(
                    onPressed: () => _tokens[pair]?.cancel(),
                    child: Text(
                      'Cancel'.tr,
                      style: TextStyle(color: OxideColors.statusBurn),
                    ),
                  ),
                ],
              ),
              LinearProgressIndicator(
                value: fraction,
                color: OxideColors.accentPrimary,
                backgroundColor: OxideColors.surfaceElevated,
              ),
              const SizedBox(height: 4),
              Text(
                fraction == null
                    ? '${_mb(progress.bytesDone)} MB downloaded'
                    : '${_mb(progress.bytesDone)} / '
                          '${_mb(progress.totalBytes)} MB · '
                          '${progress.percent.round()}%',
                style: OxideTypography.settingSubtitle,
              ),
            ],
          ),
        );
      }
      return Row(
        children: [
          Expanded(child: Text(label, style: OxideTypography.settingSubtitle)),
          if (_installed.contains(pair)) ...[
            const OxideIcon(
              'check_circle',
              size: 16,
              color: OxideColors.statusSuccess,
            ),
            TextButton(
              onPressed: () => _delete(pair),
              child: Text(
                'Delete'.tr,
                style: TextStyle(color: OxideColors.statusBurn),
              ),
            ),
          ] else
            TextButton(
              onPressed: () => _download(from, to),
              child: Text('Download'.tr),
            ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OxideIcon(
                'languages',
                size: 20,
                color: OxideColors.textSecondary,
              ),
              const SizedBox(width: 12),
              Text(lang.name, style: OxideTypography.settingTitle),
            ],
          ),
          const SizedBox(height: 4),
          direction('${lang.name} → English', toEn, lang.code, 'en'),
          direction('English → ${lang.name}', fromEn, 'en', lang.code),
        ],
      ),
    );
  }
}
