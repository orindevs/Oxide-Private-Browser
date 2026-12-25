import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../services/profiles.dart';
import '../services/spaces.dart';
import '../state/browser_provider.dart';
import '../state/profile_switch_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Local profiles: each keeps its own tabs, history, bookmarks,
/// settings and website data on this device, with no account and
/// nothing leaving the device. The limits are stated on the screen
/// itself ([Profiles.isolationNote]). Switching runs through
/// [ProfileSwitcher], which swaps the whole in-memory session.
class ProfilesScreen extends ConsumerStatefulWidget {
  const ProfilesScreen({super.key, this.onSwitched});

  final ValueChanged<OxideProfile>? onSwitched;

  @override
  ConsumerState<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends ConsumerState<ProfilesScreen> {
  List<OxideProfile> _profiles = const [];
  String _activeId = Profiles.defaultId;
  bool _loaded = false;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final profiles = await Profiles.list();
      final activeId = await Profiles.activeId();
      if (!mounted) return;
      setState(() {
        _profiles = profiles;
        _activeId = activeId;
        _loaded = true;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _loadFailed = _profiles.isEmpty;
      });
    }
  }

  Future<void> _switch(OxideProfile profile) async {
    if (profile.id == _activeId) return;
    HapticFeedback.selectionClick();
    final ok = await ref.read(profileSwitcherProvider).switchTo(profile.id);
    if (!mounted) return;
    if (!ok) {
      OxideToast.show(context, 'Could not switch profile.');
      return;
    }
    OxideToast.show(context, 'Switched to ${profile.name}.');
    widget.onSwitched?.call(profile);
    await _reload();
  }

  Future<String?> _nameDialog({
    required String title,
    required String action,
    String initial = '',
    String? excludingId,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) {
        String? error;
        return StatefulBuilder(
          builder: (context, setLocal) => AlertDialog(
            shape: oxideDialogShape,
            backgroundColor: OxideColors.surfaceElevated,
            title: Text(
              title.tr,
              style: OxideTypography.screenHeader.copyWith(fontSize: 18),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: Profiles.maxNameChars,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: OxideColors.textPrimary,
                  ),
                  decoration: dialogDeco('Profile name')
                      .copyWith(counterText: ''),
                  onChanged: (_) {
                    if (error != null) setLocal(() => error = null);
                  },
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    error!.tr,
                    style: OxideTypography.settingSubtitle.copyWith(
                      color: OxideColors.statusBurn,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              dialogCancelButton(context),
              dialogActionButton(action, () {
                final problem = Profiles.nameError(
                  controller.text,
                  _profiles,
                  excludingId: excludingId,
                );
                if (problem != null) {
                  setLocal(() => error = problem);
                  return;
                }
                Navigator.pop(context, controller.text.trim());
              }),
            ],
          ),
        );
      },
    ).whenComplete(controller.dispose);
  }

  Future<void> _create() async {
    if (_profiles.length >= Profiles.maxProfiles) {
      OxideToast.show(
        context,
        'You can have up to ${Profiles.maxProfiles} profiles.',
      );
      return;
    }
    final name = await _nameDialog(title: 'New profile', action: 'Create');
    if (name == null || !mounted) return;
    final profile = await Profiles.create(name);
    if (!mounted) return;
    if (profile == null) {
      OxideToast.show(context, 'Could not create that profile.');
      return;
    }
    OxideToast.show(context, 'Profile ${profile.name} created.');
    await _reload();
  }

  Future<void> _rename(OxideProfile profile) async {
    final name = await _nameDialog(
      title: 'Rename profile',
      action: 'Save',
      initial: profile.name,
      excludingId: profile.id,
    );
    if (name == null || !mounted) return;
    final ok = await Profiles.rename(profile.id, name);
    if (!mounted) return;
    if (!ok) OxideToast.show(context, 'Could not rename that profile.');
    await _reload();
  }

  Future<void> _delete(OxideProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: oxideDialogShape,
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Delete {0}?'.trf([profile.name]),
          style: OxideTypography.screenHeader.copyWith(fontSize: 18),
        ),
        content: Text(
          'Its tabs, history, bookmarks, notes, reading list, speed dials, downloads list, settings and website cookies and logins on this device are erased. Downloaded files stay on the device. This cannot be undone.'
              .tr,
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          dialogCancelButton(context),
          dialogActionButton(
            'Delete',
            () => Navigator.pop(context, true),
            danger: true,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final wasActive = profile.id == _activeId;
    if (wasActive) {
      // Land on the default profile first, with the full session
      // swap, so nothing keeps writing into the deleted namespace.
      final switched = await ref
          .read(profileSwitcherProvider)
          .switchTo(Profiles.defaultId);
      if (!mounted) return;
      if (!switched) {
        OxideToast.show(context, 'Could not delete that profile.');
        return;
      }
    }
    final ok = await Profiles.delete(profile.id);
    if (!mounted) return;
    if (!ok) {
      OxideToast.show(context, 'Could not delete that profile.');
      return;
    }
    await Spaces.deleteForProfile(profile.id);
    // Keep the tab state's Space ownership in step with the store.
    await ref.read(browserProvider.notifier).refreshSpaces();
    final cleared = await PlatformService.instance.clearProfileData(profile.id);
    if (!mounted) return;
    OxideToast.show(
      context,
      cleared['ok'] == true
          ? 'Profile ${profile.name} deleted.'
          : 'Profile ${profile.name} was removed, but its website data could not be erased. Restart Oxide and try deleting again if it reappears.',
    );
    if (wasActive) {
      final active = await Profiles.active();
      if (mounted) widget.onSwitched?.call(active);
    }
    await _reload();
  }

  Widget _profileRow(OxideProfile profile) {
    final active = profile.id == _activeId;
    final subtitle = [
      if (active) 'Active',
      if (profile.isDefault) 'Original data',
      if (!active && !profile.isDefault) 'Tap to switch',
    ].join(' · ');
    return InkWell(
      onTap: () => _switch(profile),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? OxideColors.accentTint
                    : OxideColors.surfaceElevated,
                border: Border.all(
                  color: active
                      ? OxideColors.accentPrimary
                      : OxideColors.borderSubtle,
                ),
              ),
              child: Center(
                child: Text(
                  profile.name.trim().isEmpty
                      ? '?'
                      : profile.name.trim()[0].toUpperCase(),
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: active
                        ? OxideColors.accentPrimary
                        : OxideColors.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(profile.name, style: OxideTypography.settingTitle),
                  const SizedBox(height: 3),
                  Text(subtitle, style: OxideTypography.settingSubtitle),
                ],
              ),
            ),
            if (active)
              OxideIcon('check', size: 20, color: OxideColors.accentPrimary),
            IconButton(
              tooltip: 'Rename profile'.tr,
              onPressed: () => _rename(profile),
              icon: OxideIcon('edit', size: 18, color: OxideColors.textMuted),
            ),
            if (!profile.isDefault)
              IconButton(
                tooltip: 'Delete profile'.tr,
                onPressed: () => _delete(profile),
                icon: OxideIcon(
                  'trash',
                  size: 18,
                  color: OxideColors.textMuted,
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Profiles',
      subtitle:
          'Separate local lists on this device. No account, '
          'nothing leaves the device.',
      children: [
        if (!_loaded)
          const CardBlock(
            children: [
              OxideLoadingState(compact: true, label: 'Loading profiles…'),
            ],
          )
        else if (_loadFailed)
          CardBlock(
            children: [
              OxideErrorState(
                compact: true,
                title: 'Could not load profiles',
                message:
                    'Your profiles are still on this device. '
                    'Nothing was changed.',
                onRetry: _reload,
              ),
            ],
          )
        else ...[
          CardBlock(
            children: [
              for (var i = 0; i < _profiles.length; i++) ...[
                if (i > 0) const DividerLine(),
                _profileRow(_profiles[i]),
              ],
            ],
          ),
          const SizedBox(height: 12),
          CardBlock(
            children: [
              ActionRow(
                title: 'New profile',
                subtitle: _profiles.length >= Profiles.maxProfiles
                    ? 'Limit of ${Profiles.maxProfiles} profiles reached'
                    : 'Starts with empty notes, bookmarks and history',
                iconName: 'plus',
                iconColor: OxideColors.accentPrimary,
                onTap: _create,
              ),
            ],
          ),
          const GroupLabel('What profiles separate'),
          CardBlock(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OxideIcon(
                      'info',
                      size: 20,
                      color: OxideColors.textSecondary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        Profiles.isolationNote,
                        style: OxideTypography.settingSubtitle,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
