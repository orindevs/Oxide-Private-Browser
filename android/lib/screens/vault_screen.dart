import 'dart:async';

import '../services/app_language.dart';

import '../widgets/oxide_toast.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/clipboard_wiper.dart';
import '../services/pwned_passwords.dart';
import '../services/platform_service.dart';
import '../services/vault_store.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/settings_kit.dart';

/// Password vault (vault). Unlock = BiometricPrompt. Auto-locks after 3 minutes idle
/// and when the screen closes. Copied passwords are cleared from the clipboard after 30 s.
class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  static const _idleLock = Duration(minutes: 3);

  final _store = VaultStore.instance;
  final _search = TextEditingController();
  final Set<String> _revealed = <String>{};
  String? _error;
  String? _errorCode;
  bool _busy = false;
  Timer? _idle;

  /// Pwned Passwords health check: results live in memory only, for this
  /// unlocked session. Cleared on lock; never written to disk or synced.
  Map<String, PasswordHealthResult> _health = const {};
  bool _healthChecking = false;
  bool _healthCancel = false;
  int _healthDone = 0;
  int _healthTotal = 0;
  String? _healthSummary;

  void _clearHealth() {
    _health = const {};
    _healthSummary = null;
    _healthCancel = true;
  }

  @override
  void dispose() {
    _idle?.cancel();
    _search.dispose();
    _store.lock();
    super.dispose();
  }

  void _touch() {
    _store.noteActivity(); // Push out the store-level idle lock too
    _idle?.cancel();
    if (!_store.isUnlocked) return;
    _idle = Timer(_idleLock, () {
      if (!mounted) return;
      _store.lock();
      setState(() {
        _revealed.clear();
        _clearHealth();
      });
    });
  }

  String _describe(String code) => vaultErrorText(code);

  /// Stored sites are origin keys (`https://host[:port]`). Rows and
  /// dialogs show the host only; the edit field keeps the full key so saving an
  /// edit never rewrites the origin the login is bound to.
  static String _displaySite(String site) =>
      site.startsWith('https://') ? site.substring('https://'.length) : site;

  /// Deletes every saved login and the vault key after a confirmation.
  Future<void> _resetVault() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Reset vault?'.tr, style: OxideTypography.screenHeader),
        content: Text(
          'This permanently deletes every saved login, card and address on this device. It cannot be undone.'
              .tr,
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton(
            'Reset',
            () => Navigator.pop(ctx, true),
            danger: true,
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // Same biometric gate as Settings clear-passwords: resetting the
    // vault deletes every login and the key, so it must prove the
    // vault biometric first.
    final gate = await PlatformService.instance.vaultConfirmClear();
    if (!mounted) return;
    if (gate['ok'] != true) {
      _snack(
        gate['reason'] == 'biometrics_unavailable'
            ? 'Set up a fingerprint or face lock first, then reset the vault.'
            : 'Vault was not reset.',
      );
      return;
    }
    final err = await _store.clearAll();
    if (!mounted) return;
    setState(() {
      _error = err == null ? null : _describe(err);
      _errorCode = null;
    });
    _snack(
      err == null
          ? 'Vault reset. You can save logins again.'
          : 'Could not reset the vault.',
    );
  }

  Future<void> _unlock() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await _store.unlock();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _errorCode = err;
      _error = err == null ? null : _describe(err);
    });
    _touch();
  }

  void _lockNow() {
    _store.lock();
    _idle?.cancel();
    setState(() {
      _revealed.clear();
      _clearHealth();
    });
  }

  /// Opt-in per run: nothing is sent until the user confirms this dialog,
  /// and only while the vault is unlocked. Each unique password sends
  /// just the first 5 characters of its SHA-1 hash to Have I Been Pwned;
  /// the match happens on this device. Results stay in memory.
  /// The breach check connects directly, outside Tor (a plain request
  /// to Have I Been Pwned), so it is refused while Tor is in any phase
  /// but off — the direct request would reveal the real IP and tie it
  /// to this session, like the VirusTotal/extension refusals. Fails
  /// closed: if the Tor state cannot be read, the check does not run.
  bool _torBlocksBreachCheck() {
    try {
      return ProviderScope.containerOf(
            context,
            listen: false,
          ).read(torProvider).phase !=
          TorPhase.off;
    } catch (_) {
      return true;
    }
  }

  Future<void> _runHealthCheck() async {
    if (_healthChecking || !_store.isUnlocked) return;
    if (_torBlocksBreachCheck()) {
      _snack(
        'Tor is on, so the breach check was not run. It would reveal your real IP. Turn Tor off to check.',
      );
      return;
    }
    _touch();
    final entries = _store.entries;
    if (entries.isEmpty) {
      _snack('No saved logins to check yet.');
      return;
    }
    final unique = entries.map((e) => e.password).toSet().length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Check saved passwords?'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          (unique == 1
                  ? entries.length == 1
                        ? 'Oxide will ask Have I Been Pwned whether each saved password appears in known breaches. Only the first 5 characters of each password\'s SHA-1 hash are sent ({0} request for {1} login); your passwords, sites and usernames never leave this device, and the match is worked out here. Results are shown only while the vault is unlocked and are not saved.'
                        : 'Oxide will ask Have I Been Pwned whether each saved password appears in known breaches. Only the first 5 characters of each password\'s SHA-1 hash are sent ({0} request for {1} logins); your passwords, sites and usernames never leave this device, and the match is worked out here. Results are shown only while the vault is unlocked and are not saved.'
                  : entries.length == 1
                  ? 'Oxide will ask Have I Been Pwned whether each saved password appears in known breaches. Only the first 5 characters of each password\'s SHA-1 hash are sent ({0} requests for {1} login); your passwords, sites and usernames never leave this device, and the match is worked out here. Results are shown only while the vault is unlocked and are not saved.'
                  : 'Oxide will ask Have I Been Pwned whether each saved password appears in known breaches. Only the first 5 characters of each password\'s SHA-1 hash are sent ({0} requests for {1} logins); your passwords, sites and usernames never leave this device, and the match is worked out here. Results are shown only while the vault is unlocked and are not saved.')
              .trf([unique, entries.length]),
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Check now'.tr,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // The vault may have auto-locked while the dialog was up.
    if (!_store.isUnlocked) {
      _snack('Vault locked. Unlock it to run the check.');
      return;
    }
    // Tor may have been switched on while the dialog was up: re-check
    // immediately before the first direct request leaves the phone.
    if (_torBlocksBreachCheck()) {
      _snack(
        'Tor is on, so the breach check was not run. It would reveal your real IP. Turn Tor off to check.',
      );
      return;
    }
    _touch();
    setState(() {
      _healthChecking = true;
      _healthCancel = false;
      _healthDone = 0;
      _healthTotal = entries.length;
      _healthSummary = null;
    });
    final report = await PwnedPasswords().checkSavedLogins(
      [
        for (final e in entries)
          PasswordHealthEntry(id: e.id, password: e.password),
      ],
      // Tor coming on mid-check stops further direct requests too.
      shouldContinue: () =>
          mounted &&
          !_healthCancel &&
          _store.isUnlocked &&
          !_torBlocksBreachCheck(),
      onProgress: (done, total) {
        if (mounted) {
          setState(() {
            _healthDone = done;
            _healthTotal = total;
          });
        }
      },
    );
    if (!mounted) return;
    setState(() {
      _healthChecking = false;
      // A lock during the check discards the results with the session.
      if (_store.isUnlocked) {
        _health = report.results;
        final parts = <String>[
          if (report.pwnedCount > 0)
            '${report.pwnedCount} found in breaches — change '
                '${report.pwnedCount == 1 ? 'it' : 'them'}',
          if (report.reusedCount > 0)
            '${report.reusedCount} reusing a password',
          if (report.weakCount > 0)
            '${report.weakCount} weak (short or one character type)',
          if (report.clearCount > 0)
            '${report.clearCount} not found in breaches',
          if (report.failedCount > 0)
            '${report.failedCount} could not be checked',
          if (report.cancelled) 'check stopped early',
        ];
        _healthSummary = parts.isEmpty
            ? 'Nothing to check.'
            : '${parts.join(' · ')}.';
      } else {
        _clearHealth();
      }
    });
    _touch();
  }

  String? _healthLine(VaultEntry e) {
    final r = _health[e.id];
    if (r == null) return null;
    final reuse = r.isReused ? ' · reused on ${r.reuseCount} logins' : '';
    final weak = r.isWeak ? ' · weak password' : '';
    return switch (r.status) {
      PasswordHealthStatus.pwned =>
        'Found in breaches ${r.breachCount} '
            '${r.breachCount == 1 ? 'time' : 'times'} — change it$reuse$weak',
      PasswordHealthStatus.clear => 'Not found in breaches$reuse$weak',
      PasswordHealthStatus.failed => 'Could not be checked$reuse$weak',
      PasswordHealthStatus.skipped => 'No password saved',
    };
  }

  void _snack(String text) => OxideToast.show(context, text);

  Future<void> _editEntry({VaultEntry? existing}) async {
    _touch();
    final site = TextEditingController(text: existing?.site ?? '');
    final user = TextEditingController(text: existing?.username ?? '');
    final pass = TextEditingController(text: existing?.password ?? '');
    // Validate inside the dialog. Invalid input shows an inline error and keeps
    // the dialog (and everything typed) open instead of silently discarding it.
    String? error;
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: oxideDialogShape,
          title: Text(
            existing == null ? 'Add login'.tr : 'Edit login'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: site,
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('Site (example.com)'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: user,
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('Username'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: pass,
                obscureText: true,
                style: TextStyle(
                  color: OxideColors.textPrimary,
                  fontFamily: OxideTypography.ui,
                ),
                decoration: dialogDeco('Password'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error!,
                    style: const TextStyle(
                      color: OxideColors.statusBurn,
                      fontSize: 13,
                      fontFamily: OxideTypography.ui,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                if (site.text.trim().isEmpty || pass.text.isEmpty) {
                  setLocal(
                    () => error =
                        'Site and password are required. Nothing was saved.'.tr,
                  );
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: Text(
                'Save'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final siteText = site.text;
    final userText = user.text;
    final passText = pass.text;
    // Dispose after the dialog exit animation: showDialog completes at
    // pop, while its TextFields are still building during the fade.
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        site.dispose();
        user.dispose();
        pass.dispose();
      }),
    );
    if (save != true || !mounted) return;

    // The same site + username already saved (case-insensitive site, trimmed
    // username, matching importRows) is updated in place after confirmation, instead of
    // creating a duplicate that breaks single-login autofill. Applies to Add and to an
    // Edit that would collide with a different entry.
    var targetId = existing?.id;
    VaultEntry? duplicate;
    for (final e in _store.entries) {
      if (e.id != existing?.id &&
          e.site.trim().toLowerCase() == siteText.trim().toLowerCase() &&
          e.username.trim() == userText.trim()) {
        duplicate = e;
        break;
      }
    }
    if (duplicate != null) {
      final dup = duplicate;
      final replace = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: oxideDialogShape,
          title: Text(
            'Login already exists'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: Text(
            dup.username.isEmpty
                ? 'A login for {0} (no username) is already saved. Replace its password with the one you just entered?'
                      .trf([_displaySite(dup.site)])
                : 'A login for {0} ({1}) is already saved. Replace its password with the one you just entered?'
                      .trf([_displaySite(dup.site), dup.username]),
            style: OxideTypography.settingSubtitle,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                'Replace'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (replace != true) {
        _snack('Nothing saved. The existing login was kept.');
        return;
      }
      targetId = dup.id;
    }

    setState(() => _busy = true);
    final err = await _store.upsert(
      id: targetId,
      site: siteText,
      username: userText,
      password: passText,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err == null)
        _clearHealth(); // stale verdicts must not survive an edit
    });
    _snack(
      err == null
          ? (duplicate != null
                ? 'Updated the existing login.'
                : 'Saved to vault.')
          : 'Save failed: ${_describe(err)}',
    );
    _touch();
  }

  Future<void> _delete(VaultEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Delete login?'.tr, style: OxideTypography.screenHeader),
        content: Text(
          e.username.isEmpty
              ? '{0} (no username) will be removed.'.trf([_displaySite(e.site)])
              : '{0} ({1}) will be removed.'.trf([
                  _displaySite(e.site),
                  e.username,
                ]),
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Delete'.tr,
              style: TextStyle(
                color: OxideColors.statusBurn,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final err = await _store.remove(e.id);
    if (!mounted) return;
    _snack(err == null ? 'Login deleted.' : 'Delete failed: ${_describe(err)}');
    setState(() {
      if (err == null) _clearHealth();
    });
    _touch();
  }

  // The shared wiper serialises copies and only clears a secret it
  // copied, so a second copy (or something copied elsewhere) is never erased
  // by this screen's old local delayed wipe.
  Future<void> _copy(String value, String label) async {
    _touch();
    try {
      await ClipboardWiper.copySecret(value);
    } catch (_) {
      if (mounted) _snack('Could not copy. Try again.');
      return;
    }
    if (mounted) _snack('$label copied. Clipboard clears in 30 s.');
  }

  @override
  Widget build(BuildContext context) {
    if (!_store.isUnlocked) {
      return SubScreen(
        title: 'Saved Logins',
        subtitle: 'Encrypted on this device. Unlocking needs your fingerprint or face.',
        children: [
          CardBlock(
            children: [
              ActionRow(
                title: _busy ? 'Waiting for biometrics…' : 'Unlock vault',
                subtitle: 'Fingerprint or face unlock, strong locks only',
                iconName: 'lock',
                onTap: () {
                  if (!_busy) _unlock();
                },
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
              child: Text(
                _error!,
                style: const TextStyle(
                  color: OxideColors.statusBurn,
                  fontSize: 13,
                  fontFamily: OxideTypography.ui,
                ),
              ),
            ),
          if (_errorCode != null && vaultNeedsReset(_errorCode!))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: CardBlock(
                children: [
                  ActionRow(
                    title: 'Reset vault',
                    subtitle: 'Deletes every saved login on this device',
                    iconName: 'trash',
                    onTap: _resetVault,
                  ),
                ],
              ),
            ),
        ],
      );
    }

    final q = _search.text.trim().toLowerCase();
    final entries =
        _store.entries
            .where(
              (e) =>
                  q.isEmpty ||
                  e.site.toLowerCase().contains(q) ||
                  e.username.toLowerCase().contains(q),
            )
            .toList()
          ..sort(
            (a, b) => a.site.toLowerCase().compareTo(b.site.toLowerCase()),
          );

    final rows = <Widget>[];
    for (var i = 0; i < entries.length; i++) {
      if (i > 0) rows.add(const DividerLine());
      rows.add(_entryRow(entries[i]));
    }

    // (Task D): the title follows VaultStore.count, so it updates after an add, delete or import.
    return ValueListenableBuilder<int?>(
      valueListenable: _store.count,
      builder: (context, count, _) => SubScreen(
        title: 'Vault (${count ?? _store.entries.length} logins)',
        subtitle: 'Unlocked for 3 minutes of inactivity.',
        children: [
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: OxideGlass.cardDecoration(context, radius: 12),
            child: Row(
              children: [
                OxideIcon('search', size: 18, color: OxideColors.textMuted),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _search,
                    onChanged: (_) {
                      _touch();
                      setState(() {});
                    },
                    style: TextStyle(
                      color: OxideColors.textPrimary,
                      fontSize: 14,
                      fontFamily: OxideTypography.ui,
                    ),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      hintText: 'Search logins'.tr,
                      hintStyle: TextStyle(
                        color: OxideColors.textMuted,
                        fontFamily: OxideTypography.ui,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_store.entries.isEmpty)
            CardBlock(
              children: [
                const OxideEmptyState(
                  compact: true,
                  icon: 'key',
                  title: 'No saved logins yet',
                  message:
                      'Add one below. Passwords are encrypted with '
                      'a key that never leaves your phone\'s secure storage.',
                ),
              ],
            )
          else
            CardBlock(
              children: rows.isEmpty
                  ? [
                      OxideEmptyState(
                        compact: true,
                        icon: 'search',
                        title: 'No matches for your search.',
                        message:
                            'Try a different search, or clear it to '
                            'see every saved login.',
                        actionLabel: 'Clear search',
                        onAction: () => setState(_search.clear),
                      ),
                    ]
                  : rows,
            ),
          const SizedBox(height: 16),
          const GroupLabel('Password health'),
          CardBlock(
            children: [
              ActionRow(
                title: _healthChecking
                    ? 'Checking $_healthDone of $_healthTotal…'
                    : 'Check saved passwords against breaches',
                subtitle:
                    _healthSummary ??
                    'Have I Been Pwned, opt-in each time. Only a '
                        '5-character hash prefix is sent per password.',
                iconName: 'shield_check',
                trailing: _healthChecking
                    ? TextButton(
                        onPressed: () => setState(() => _healthCancel = true),
                        child: Text(
                          'Stop'.tr,
                          style: TextStyle(color: OxideColors.statusBurn),
                        ),
                      )
                    : null,
                onTap: () {
                  if (!_healthChecking) _runHealthCheck();
                },
              ),
            ],
          ),
          const SizedBox(height: 16),
          const GroupLabel('Payment cards'),
          CardBlock(
            children: [
              if (_store.cards.isEmpty)
                const OxideEmptyState(
                  compact: true,
                  icon: 'credit_card',
                  title: 'No cards saved',
                  message:
                      'Cards stay in this encrypted vault and '
                      'never sync.',
                ),
              for (final c in _store.cards) ...[
                if (c != _store.cards.first) const DividerLine(),
                ActionRow(
                  title: c.label.isEmpty
                      ? 'Card ${c.masked}'
                      : '${c.label} · ${c.masked}',
                  subtitle:
                      '${c.holder} · expires ${c.expiryMonth}/${c.expiryYear}',
                  iconName: 'credit_card',
                  onTap: () => _editCard(existing: c),
                ),
              ],
              if (_store.cards.isNotEmpty) const DividerLine(),
              ActionRow(
                title: 'Add card',
                subtitle: 'Number, expiry, security code',
                iconName: 'plus',
                onTap: () => _editCard(),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const GroupLabel('Addresses'),
          CardBlock(
            children: [
              if (_store.addresses.isEmpty)
                const OxideEmptyState(
                  compact: true,
                  icon: 'map_pin',
                  title: 'No addresses saved',
                  message:
                      'Addresses stay in this encrypted vault and '
                      'never sync.',
                ),
              for (final a in _store.addresses) ...[
                if (a != _store.addresses.first) const DividerLine(),
                ActionRow(
                  title: a.label.isEmpty ? a.name : '${a.label} · ${a.name}',
                  subtitle: '${a.street}, ${a.city} ${a.postalCode}',
                  iconName: 'map_pin',
                  onTap: () => _editAddress(existing: a),
                ),
              ],
              if (_store.addresses.isNotEmpty) const DividerLine(),
              ActionRow(
                title: 'Add address',
                subtitle: 'Name, street, city, postal code',
                iconName: 'plus',
                onTap: () => _editAddress(),
              ),
            ],
          ),
          const SizedBox(height: 16),
          CardBlock(
            children: [
              ActionRow(
                title: 'Add login',
                subtitle: 'Site, username, password',
                iconName: 'plus',
                onTap: () => _editEntry(),
              ),
              const DividerLine(),
              ActionRow(
                title: 'Lock vault now',
                iconName: 'lock',
                onTap: _lockNow,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Card/address editor. Validation and the actual (biometric) save run
  /// *inside* the dialog: it only closes once the vault write has
  /// persisted. The old flow closed first and reported failure in a
  /// 1.8 s toast, so an invalid card (or a failed biometric write on a
  /// device with no fingerprint enrolled) looked like Save silently did
  /// nothing and everything typed was lost.
  Future<String?> _profileDialog(
    String title,
    Map<String, String> initial, {
    Set<String> obscure = const {},
    required String? Function(Map<String, String> values) validate,
    required Future<String?> Function(Map<String, String> values) onSave,
    Future<String?> Function()? onDelete,
  }) async {
    final ctrls = {
      for (final e in initial.entries)
        e.key: TextEditingController(text: e.value),
    };
    String? error;
    var busy = false;
    final ok = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> attempt(
            Future<String?> Function() action, {
            String result = 'saved',
          }) async {
            if (busy) return;
            _touch();
            setLocal(() {
              busy = true;
              error = null;
            });
            String? err;
            try {
              err = await action();
            } catch (_) {
              err = 'unknown';
            }
            if (!ctx.mounted) return;
            if (err == null) {
              Navigator.pop(ctx, result);
            } else {
              setLocal(() {
                busy = false;
                error = _describe(err!);
              });
            }
          }

          return AlertDialog(
            backgroundColor: OxideColors.surfaceElevated,
            shape: oxideDialogShape,
            title: Text(title.tr, style: OxideTypography.screenHeader),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in ctrls.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: TextField(
                        controller: e.value,
                        obscureText: obscure.contains(e.key),
                        enabled: !busy,
                        // Typing is vault activity: don't idle-lock
                        // (and clear the list) mid-entry.
                        onChanged: (_) => _touch(),
                        style: TextStyle(
                          color: OxideColors.textPrimary,
                          fontFamily: OxideTypography.ui,
                          fontSize: 14,
                        ),
                        decoration: dialogDeco(e.key),
                      ),
                    ),
                  if (busy)
                    Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Text(
                        'Waiting for biometrics to save…'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        error!.tr,
                        style: const TextStyle(
                          color: OxideColors.statusBurn,
                          fontSize: 13,
                          fontFamily: OxideTypography.ui,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              if (onDelete != null)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => attempt(onDelete, result: 'deleted'),
                  child: Text(
                    'Delete'.tr,
                    style: TextStyle(color: OxideColors.statusBurn),
                  ),
                ),
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(ctx),
                child: Text(
                  'Cancel'.tr,
                  style: TextStyle(color: OxideColors.textSecondary),
                ),
              ),
              dialogActionButton(busy ? 'Saving…' : 'Save', () {
                if (busy) return;
                final values = {
                  for (final e in ctrls.entries) e.key: e.value.text,
                };
                final invalid = validate(values);
                if (invalid != null) {
                  _touch();
                  setLocal(() => error = invalid);
                  return;
                }
                attempt(() => onSave(values));
              }),
            ],
          );
        },
      ),
    );
    // As above: let the exit animation finish before disposing.
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        for (final c in ctrls.values) {
          c.dispose();
        }
      }),
    );
    return ok;
  }

  Future<void> _editCard({VaultCard? existing}) async {
    _touch();
    final saved = await _profileDialog(
      existing == null ? 'Add card' : 'Edit card',
      {
        'Label': existing?.label ?? '',
        'Card number': existing?.number ?? '',
        'Name on card': existing?.holder ?? '',
        'Expiry month (MM)': existing?.expiryMonth ?? '',
        'Expiry year (YYYY)': existing?.expiryYear ?? '',
        'Security code': existing?.cvv ?? '',
      },
      obscure: {'Card number', 'Security code'},
      validate: (v) => VaultCard.validationError(
        number: v['Card number']!,
        expiryMonth: v['Expiry month (MM)']!,
        expiryYear: v['Expiry year (YYYY)']!,
        cvv: v['Security code']!,
      ),
      onSave: (v) => _store.upsertCard(
        id: existing?.id,
        label: v['Label']!,
        number: v['Card number']!,
        holder: v['Name on card']!,
        expiryMonth: v['Expiry month (MM)']!,
        expiryYear: v['Expiry year (YYYY)']!,
        cvv: v['Security code']!,
      ),
      onDelete: existing == null ? null : () => _store.removeCard(existing.id),
    );
    if (!mounted) return;
    setState(() {});
    if (saved == 'saved') _snack('Card saved to vault.');
    if (saved == 'deleted') _snack('Card deleted.');
    _touch();
  }

  Future<void> _editAddress({VaultAddress? existing}) async {
    _touch();
    final saved = await _profileDialog(
      existing == null ? 'Add address' : 'Edit address',
      {
        'Label': existing?.label ?? '',
        'Full name': existing?.name ?? '',
        'Street': existing?.street ?? '',
        'City': existing?.city ?? '',
        'Region': existing?.region ?? '',
        'Postal code': existing?.postalCode ?? '',
        'Country': existing?.country ?? '',
        'Phone': existing?.phone ?? '',
        'Email': existing?.email ?? '',
      },
      validate: (v) =>
          v['Full name']!.trim().isEmpty || v['Street']!.trim().isEmpty
          ? 'Name and street address are required. Nothing was saved.'
          : null,
      onSave: (v) => _store.upsertAddress(
        id: existing?.id,
        label: v['Label']!,
        name: v['Full name']!,
        street: v['Street']!,
        city: v['City']!,
        region: v['Region']!,
        postalCode: v['Postal code']!,
        country: v['Country']!,
        phone: v['Phone']!,
        email: v['Email']!,
      ),
      onDelete: existing == null
          ? null
          : () => _store.removeAddress(existing.id),
    );
    if (!mounted) return;
    setState(() {});
    if (saved == 'saved') _snack('Address saved to vault.');
    if (saved == 'deleted') _snack('Address deleted.');
    _touch();
  }

  Widget _entryRow(VaultEntry e) {
    final shown = _revealed.contains(e.id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_displaySite(e.site), style: OxideTypography.settingTitle),
          const SizedBox(height: 2),
          Text(
            e.username.isEmpty ? 'No username' : e.username,
            style: OxideTypography.settingSubtitle,
          ),
          if (_healthLine(e) case final line?) ...[
            const SizedBox(height: 4),
            Text(
              line,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color:
                    _health[e.id]?.status == PasswordHealthStatus.pwned ||
                        (_health[e.id]?.isWeak ?? false)
                    ? OxideColors.statusBurn
                    : OxideColors.textSecondary,
              ),
            ),
          ],
          if (shown) ...[
            const SizedBox(height: 6),
            SelectableText(
              e.password,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontFamily: OxideTypography.ui,
                fontSize: 13,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              _pill(shown ? 'Hide' : 'Show', () {
                _touch();
                setState(
                  () => shown ? _revealed.remove(e.id) : _revealed.add(e.id),
                );
              }),
              _pill('Copy', () => _copy(e.password, 'Password')),
              _pill('Edit', () => _editEntry(existing: e)),
              _pill('Delete', () => _delete(e), danger: true),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pill(String label, VoidCallback onTap, {bool danger = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: OxideColors.surfaceElevated,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: danger ? OxideColors.statusBurn : OxideColors.borderSubtle,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFamily: OxideTypography.ui,
              color: danger
                  ? OxideColors.statusBurn
                  : OxideColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
