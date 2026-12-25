import 'package:flutter/material.dart';
import '../services/app_language.dart';

import '../theme/oxide_colors.dart';
import '../services/network_insights.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_layout.dart';

/// Shown in place of a page that failed to load. Retry reloads the same address.
/// The status line is the owner's wording, and the second button opens the same address
/// in a Tor tab inside the app. It never hands the address to another browser.
class LoadErrorCard extends StatelessWidget {
  const LoadErrorCard({
    super.key,
    required this.message,
    required this.url,
    required this.onRetry,
    this.onOpenTorTab,
    this.code,
    this.offline = false,
    this.retrying = false,
    this.onOpenHome,
    this.onOpenReadingList,
    this.onOpenDownloads,
  });

  final String message;
  final String url;

  /// The phone has no internet connection. The title says so plainly, the
  /// Tor button is hidden (Tor cannot help offline), and the local
  /// surfaces below are offered instead.
  final bool offline;

  /// Tor first-load auto-retry in progress: connecting wording, spinner,
  /// no Try again button (native retries with backoff).

  /// Local surfaces that work with no connection. Null hides the button.
  final VoidCallback? onOpenHome;
  final VoidCallback? onOpenReadingList;
  final VoidCallback? onOpenDownloads;

  /// A short error code for Tor failures (for example NET_TIMEOUT), shown as a small caption. Null hides it.
  final String? code;
  final VoidCallback onRetry;

  /// Opens [url] in a new onion (Tor) tab. Null hides the button (for example on a Tor tab).
  final VoidCallback? onOpenTorTab;
  final bool retrying;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: OxideColors.bgCanvas,
      child: Center(
        // Long messages / short screens scroll instead of overflowing.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: OxideContentWidth(
            maxWidth: kOxideSheetMaxWidth,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (retrying)
                  const CircularProgressIndicator()
                else
                  OxideIcon(
                    offline ? 'wifi_off' : 'globe',
                    color: OxideColors.textMuted,
                    size: 40,
                  ),
                const SizedBox(height: 16),
                Text(
                  retrying
                      ? 'Connecting through Tor…'
                      : offline
                      ? 'No internet connection'
                      : "This site can't be reached or may be restricted on this network",
                  style: OxideTypography.screenHeader,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  message.tr,
                  style: OxideTypography.settingSubtitle,
                  textAlign: TextAlign.center,
                ),
                // TLS warning: a certificate failure is a security
                // stop, not a network hiccup. Say so plainly, in amber, and
                // make clear there is no bypass to tap through.
                if (TlsWarnings.isCertificateMessage(message)) ...[
                  const SizedBox(height: 14),
                  Container(
                    key: const ValueKey('tls-warning'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: OxideColors.statusSlow.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: OxideColors.statusSlow.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        OxideIcon(
                          'triangle_alert',
                          size: 18,
                          color: OxideColors.statusSlow,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            ('Security warning: this connection could not be '
                            'verified, so Oxide blocked it. Do not enter '
                            'passwords or payment details for this site. '
                            'There is no bypass.').tr,
                            textAlign: TextAlign.left,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 12,
                              height: 1.45,
                              color: OxideColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (code != null && code!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    code!,
                    key: const ValueKey('load-error-code'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 11,
                      letterSpacing: 0.4,
                      color: OxideColors.textMuted,
                    ),
                  ),
                ],
                if (url.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      color: OxideColors.textMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                if (!retrying)
                  FilledButton(
                    onPressed: onRetry,
                    child: Text('Try again'.tr),
                  ),
                if (offline &&
                    (onOpenHome != null ||
                        onOpenReadingList != null ||
                        onOpenDownloads != null)) ...[
                  const SizedBox(height: 14),
                  Text(
                    'Available offline'.tr,
                    style: OxideTypography.settingSubtitle,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (onOpenHome != null)
                        OutlinedButton.icon(
                          key: const ValueKey('offline-home'),
                          onPressed: onOpenHome,
                          icon: OxideIcon(
                            'home',
                            size: 18,
                            color: OxideColors.textSecondary,
                          ),
                          label: Text('Home'.tr),
                        ),
                      if (onOpenReadingList != null)
                        OutlinedButton.icon(
                          key: const ValueKey('offline-reading'),
                          onPressed: onOpenReadingList,
                          icon: OxideIcon(
                            'reader',
                            size: 18,
                            color: OxideColors.textSecondary,
                          ),
                          label: Text('Reading List'.tr),
                        ),
                      if (onOpenDownloads != null)
                        OutlinedButton.icon(
                          key: const ValueKey('offline-downloads'),
                          onPressed: onOpenDownloads,
                          icon: OxideIcon(
                            'download',
                            size: 18,
                            color: OxideColors.textSecondary,
                          ),
                          label: Text('Downloads'.tr),
                        ),
                    ],
                  ),
                ],
                if (!offline &&
                    onOpenTorTab != null &&
                    !TlsWarnings.isCertificateMessage(message)) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: onOpenTorTab,
                    icon: OxideIcon(
                      'onion_circuit',
                      size: 18,
                      color: OxideColors.statusOnion,
                    ),
                    label: Text('Open in Tor Tab'.tr),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Opens this address in a Tor tab in Oxide.'.tr,
                    style: OxideTypography.settingSubtitle,
                    textAlign: TextAlign.center,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
