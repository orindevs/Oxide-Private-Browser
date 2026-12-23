import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/nas_backup.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_layout.dart';
import '../widgets/oxide_progress.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';
import 'backup_transfer.dart';

/// Backup to your own NAS (WebDAV), encrypted.
/// No Oxide server, no account: the phone talks directly to the WebDAV
/// folder the user enters, and only ever uploads the passphrase-encrypted
/// `.oxidebackup` file from [prepareEncryptedBackup]. Restore downloads
/// a file and hands it to the existing preview/apply restore flow.
/// The WebDAV password is never saved — URL and username only.
class NasBackupScreen extends ConsumerStatefulWidget {
  const NasBackupScreen({super.key});

  @override
  ConsumerState<NasBackupScreen> createState() => _NasBackupScreenState();
}

class _NasBackupScreenState extends ConsumerState<NasBackupScreen> {
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _client = NasBackupClient();

  bool _allowLanHttp = false;
  bool _loaded = false;
  bool _loadFailed = false;
  String? _busy;
  double? _progressFraction;
  String? _progressDetail;
  bool _cancelling = false;
  String? _status;
  bool _statusIsError = false;
  List<NasRemoteBackup>? _backups;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    try {
      final s = await NasBackupSettings.load();
      if (!mounted) return;
      setState(() {
        _url.text = s.url;
        _username.text = s.username;
        _allowLanHttp = s.allowLanHttp;
        _loaded = true;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  /// Validates the form; on success also persists URL/username/opt-in
  /// (never the password). Returns null after showing the problem.
  Future<NasBackupConfig?> _config() async {
    final check = validateNasUrl(_url.text, allowLanHttp: _allowLanHttp);
    if (!check.ok) {
      _showStatus(check.error!, error: true);
      return null;
    }
    final config = NasBackupConfig(
      baseUri: check.uri!,
      username: _username.text.trim(),
      allowLanHttp: _allowLanHttp,
    );
    await NasBackupSettings(
      url: config.baseUri.toString(),
      username: config.username,
      allowLanHttp: _allowLanHttp,
    ).save();
    return config;
  }

  void _showStatus(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusIsError = error;
    });
  }

  Future<void> _run(String label, Future<void> Function() op) async {
    if (_busy != null) return;
    setState(() {
      _busy = label;
      _progressFraction = null;
      _progressDetail = null;
      _cancelling = false;
    });
    _client.onProgress = (done, total) {
      if (!mounted) return;
      setState(() {
        _progressFraction = (total != null && total > 0)
            ? (done / total).clamp(0.0, 1.0)
            : null;
        _progressDetail = total != null && total > 0
            ? '${_fmtBytes(done)} of ${_fmtBytes(total)}'
            : '${_fmtBytes(done)} so far';
      });
    };
    try {
      await op();
    } on NasBackupException catch (e) {
      _showStatus(
        e.kind == NasErrorKind.cancelled
            ? 'Cancelled. Nothing was changed on this phone.'
            : e.message,
        error: e.kind != NasErrorKind.cancelled,
      );
    } catch (_) {
      _showStatus('Something went wrong. Nothing was changed.', error: true);
    } finally {
      _client.onProgress = null;
      if (mounted) {
        setState(() {
          _busy = null;
          _progressFraction = null;
          _progressDetail = null;
          _cancelling = false;
        });
      }
    }
  }

  static String _fmtBytes(int bytes) => bytes >= 1024 * 1024
      ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).ceil()} KB';

  String get _busyLabel => switch (_busy) {
    'upload' => 'Uploading encrypted backup…',
    'restore' => 'Downloading backup…',
    _ => 'Talking to your NAS…',
  };

  Future<void> _testAndList() => _run('test', () async {
    final config = await _config();
    if (config == null) return;
    final backups = await _client.listBackups(config, _password.text);
    if (!mounted) return;
    setState(() => _backups = backups);
    _showStatus(
      backups.isEmpty
          ? 'Connected. No Oxide backups in that folder yet.'
          : 'Connected. ${backups.length} Oxide '
                '${backups.length == 1 ? 'backup' : 'backups'} found.',
    );
  });

  Future<void> _upload() => _run('upload', () async {
    final config = await _config();
    if (config == null || !mounted) return;
    // Same include/passphrase/trim/encrypt flow as the local backup;
    // only the destination differs. Plaintext never leaves the phone.
    final file = await prepareEncryptedBackup(
      context,
      ref,
      nameFor: nasBackupFileName,
    );
    if (file == null || !mounted) return;
    await _client.uploadBackup(
      config,
      _password.text,
      name: file.name,
      encryptedText: file.text,
    );
    if (!mounted) return;
    _showStatus('Encrypted backup uploaded as ${file.name}.');
    OxideToast.show(context, 'Backup uploaded to your NAS, encrypted.');
    // Refresh the listing best-effort; the upload already succeeded.
    try {
      final backups = await _client.listBackups(config, _password.text);
      if (mounted) setState(() => _backups = backups);
    } catch (_) {}
  });

  Future<void> _restore(NasRemoteBackup backup) async {
    if (_busy != null) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Restore this backup?',
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          '${backup.name}\n\nIt will be downloaded from your NAS, then '
          'you enter its passphrase and preview what to restore — '
          'nothing is applied before that preview.',
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton('Download', () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (go != true || !mounted) return;
    await _run('restore', () async {
      final config = await _config();
      if (config == null || !mounted) return;
      final encrypted = await _client.downloadBackup(
        config,
        _password.text,
        backup,
      );
      if (!mounted) return;
      await restoreEncryptedBackupText(context, ref, encrypted);
    });
  }

  Future<void> _toggleLanHttp(bool value) async {
    if (!value) {
      setState(() => _allowLanHttp = false);
      return;
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Allow http on your network?',
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          'Plain http is not encrypted. Anyone on the same network '
          'could read your NAS username and password as they are sent, '
          'and could replace files in that folder.\n\n'
          'The backup file itself is still passphrase-encrypted, and '
          'Oxide only allows http to addresses on your own network — '
          'never to the internet. Prefer https if your NAS offers it.',
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton(
            'Allow LAN http',
            () => Navigator.pop(ctx, true),
            danger: true,
          ),
        ],
      ),
    );
    if (go == true && mounted) setState(() => _allowLanHttp = true);
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    required String hint,
    bool obscure = false,
    TextInputType? keyboardType,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: OxideTypography.settingTitle),
          const SizedBox(height: 6),
          TextField(
            controller: controller,
            obscureText: obscure,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: keyboardType,
            style: TextStyle(
              color: OxideColors.textPrimary,
              fontFamily: OxideTypography.ui,
              fontSize: 14,
            ),
            decoration: dialogDeco(hint),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _busyTrailing(String label) => _busy == label
      ? SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: OxideColors.accentPrimary,
          ),
        )
      : OxideIcon('chevron_right', color: OxideColors.textMuted, size: 20);

  String _backupSubtitle(NasRemoteBackup b) {
    final parts = <String>[];
    final m = b.modified?.toLocal();
    if (m != null) {
      String two(int v) => v.toString().padLeft(2, '0');
      parts.add(
        '${m.year}-${two(m.month)}-${two(m.day)} ${two(m.hour)}:${two(m.minute)}',
      );
    }
    final size = b.sizeBytes;
    if (size != null) {
      parts.add(
        size >= 1024 * 1024
            ? '${(size / (1024 * 1024)).toStringAsFixed(1)} MB'
            : '${(size / 1024).ceil()} KB',
      );
    }
    parts.add('Tap to download and restore');
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final httpWarning =
        _url.text.trim().toLowerCase().startsWith('http://') && _allowLanHttp;
    return SubScreen(
      title: 'NAS Backup (WebDAV)',
      subtitle:
          'Your own NAS only — Oxide runs no server and has no account. '
          'Only the passphrase-encrypted backup file is uploaded; the '
          'NAS never sees your data or passphrase.',
      children: [
        if (_loadFailed)
          CardBlock(
            children: [
              OxideErrorState(
                compact: true,
                title: 'Could not load NAS settings',
                message:
                    'Your saved NAS address could not be read. '
                    'Nothing was changed.',
                onRetry: _loadSettings,
              ),
            ],
          )
        else if (!_loaded)
          const CardBlock(
            children: [
              OxideLoadingState(compact: true, label: 'Loading NAS settings…'),
            ],
          )
        else ...[
          const GroupLabel('Your NAS'),
          CardBlock(
            children: [
              _field(
                label: 'WebDAV folder URL',
                controller: _url,
                hint: 'https://nas.example.com/oxide/',
                keyboardType: TextInputType.url,
                onChanged: (_) => setState(() {}),
              ),
              const DividerLine(),
              _field(
                label: 'Username',
                controller: _username,
                hint: 'NAS username',
              ),
              const DividerLine(),
              _field(
                label: 'Password',
                controller: _password,
                hint: 'Never saved — asked each visit',
                obscure: true,
              ),
              const DividerLine(),
              ToggleRow(
                title: 'Allow http on my network',
                subtitle:
                    'Only for a NAS on your own network without https. '
                    'Anyone on that network could read the NAS password.',
                value: _allowLanHttp,
                iconName: 'alert_circle',
                onChanged: _toggleLanHttp,
              ),
            ],
          ),
          if (httpWarning)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OxideIcon(
                    'alert_circle',
                    size: 16,
                    color: OxideColors.statusBurn,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'This connection is unencrypted http on your '
                      'network. The backup file stays encrypted, but '
                      'the NAS password does not.',
                      style: OxideTypography.settingSubtitle.copyWith(
                        color: OxideColors.statusBurn,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const GroupLabel('Backup'),
          CardBlock(
            children: [
              ActionRow(
                title: 'Test connection',
                subtitle: 'Checks the folder and lists Oxide backups',
                iconName: 'hard_drive',
                trailing: _busyTrailing('test'),
                onTap: _testAndList,
              ),
              const DividerLine(),
              ActionRow(
                title: 'Upload encrypted backup',
                subtitle:
                    'Same passphrase-locked file as local backup. '
                    'Saved logins are not included.',
                iconName: 'upload',
                trailing: _busyTrailing('upload'),
                onTap: _upload,
              ),
            ],
          ),
          if (_busy != null) ...[
            const SizedBox(height: 12),
            CardBlock(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: OxideProgress(
                    label: _busyLabel,
                    fraction: _progressFraction,
                    detail: _progressDetail,
                    cancelling: _cancelling,
                    onCancel: _busy == 'test'
                        ? null
                        : () {
                            setState(() => _cancelling = true);
                            _client.cancelActive();
                          },
                  ),
                ),
              ],
            ),
          ],
          if (_status != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OxideIcon(
                    _statusIsError ? 'alert_circle' : 'check_circle',
                    size: 16,
                    color: _statusIsError
                        ? OxideColors.statusBurn
                        : OxideColors.statusSuccess,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _status!,
                      style: OxideTypography.settingSubtitle.copyWith(
                        color: _statusIsError
                            ? OxideColors.statusBurn
                            : OxideColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (_backups != null) ...[
            const GroupLabel('Backups on your NAS'),
            CardBlock(
              children: [
                if (_backups!.isEmpty)
                  const OxideEmptyState(
                    compact: true,
                    icon: 'hard_drive',
                    title: 'No backups on your NAS yet',
                    message:
                        'Upload an encrypted backup and it will '
                        'appear here for restore.',
                  )
                else
                  for (final (i, backup) in _backups!.indexed) ...[
                    if (i > 0) const DividerLine(),
                    ActionRow(
                      title: backup.name,
                      subtitle: _backupSubtitle(backup),
                      iconName: 'download',
                      trailing: _busyTrailing('restore'),
                      onTap: () => _restore(backup),
                    ),
                  ],
              ],
            ),
          ],
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'The folder URL and username are saved on this phone. '
              'The password is not saved anywhere and is asked for '
              'each time you open this screen. Keep the backup '
              'passphrase safe — without it a backup cannot be opened, '
              'and Oxide cannot recover it.',
              style: OxideTypography.settingSubtitle,
            ),
          ),
        ],
      ],
    );
  }
}
