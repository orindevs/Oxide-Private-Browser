import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Privacy Policy, opened from Settings > About Oxide Browser.
/// Written to match what the app actually does, including the exceptions a
/// "local only" browser still has: Google Translate is on by default on
/// fresh installs (page text goes to Google only when the user taps
/// Translate, never in private/Tor tabs), uBlock Origin is on by default
/// and installs through Mozilla Add-ons, filter lists update from their
/// named publishers, favicon hostnames go to DuckDuckGo/Google, weather
/// is opt-in via Open-Meteo, and the optional HIBP/VirusTotal checks and
/// SponsorBlock module send only hashes/hash prefixes. The chosen search
/// engine / encrypted-DNS provider see what any browser would send them.
/// Everything else stays on the device:
/// no telemetry, no accounts, no server sync, no ads, no AI, no VPN, no
/// crypto wallet.
class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  static const String effectiveDate = '22 December 2026';
  static const String contactEmail = 'qashi@orindevelopers.com';

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Privacy Policy',
      subtitle: 'Effective $effectiveDate · Orin Developers',
      children: [
        _hero(context),
        const SizedBox(height: 14),
        const _Section(
          icon: 'shield_check',
          title: 'The short version',
          paragraphs: [
            'Oxide Browser is built to keep your browsing on your device. '
                'Orin Developers does not collect, receive, sell, or share '
                'your personal data. There is no Oxide account, analytics, '
                'advertising, AI service, VPN, or server sync, and no Oxide '
                'server that your browsing goes through.',
            'A web browser still has to talk to the internet to load pages, '
                'and a few optional features talk to third parties. This '
                'policy names every one of those cases plainly, so you can '
                'turn off anything you do not want.',
            'This policy covers Oxide Browser for Android '
                '(com.oxide.orin). Oxide Desktop is a separate app with '
                'its own disclosures.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'lock',
          title: 'What Oxide never does',
          bullets: [
            'No telemetry, analytics, or usage tracking.',
            'No crash reporting or diagnostics sent anywhere.',
            'No advertising, ad profiles, or data sale.',
            'No user accounts, and no server sync of your data.',
            'No built-in AI assistant or AI page processing.',
            'No VPN service and no crypto wallet.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'hard_drive',
          title: 'Data stored on your device',
          paragraphs: [
            'To work as a browser, Oxide stores data locally on your '
                'device only: your history, bookmarks, open tabs, '
                'downloads, settings, cookies and site data, favicons, '
                'reading list, notes, installed extensions, downloaded '
                'filter lists, and — if you save them — passwords and '
                'cards in the local encrypted vault, protected by your '
                'device biometrics.',
            'Your history, bookmarks and settings are encrypted on '
                'the device with a key held in Android secure storage '
                '(StrongBox where the phone has one). Saved passwords '
                'and cards use a separate biometric-locked vault key. '
                'This protects the stored data if the phone storage is '
                'extracted; it does not hide data from someone using '
                'the unlocked phone.',
            'Private and Tor browsing data is kept separate and is not '
                'recorded in your normal browsing history. This local '
                'data is not sent to Orin Developers. Clear it in '
                'Settings, use Burn to wipe private-session data, or '
                'uninstall the app.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'globe',
          title: 'Websites you visit',
          paragraphs: [
            'When you open a website, that site (and the services it '
                'loads) can see what any browser reveals to load a page, '
                'such as your IP address, the page you requested, and '
                'cookies it has set. Oxide blocks many trackers and ads '
                'and sends Global Privacy Control signals, but it cannot '
                'make a website you choose to visit unaware of your visit. '
                'Each website has its own privacy policy.',
            'Permissions (camera, microphone, location, notifications, '
                'biometrics) are requested at runtime only for the feature '
                'or website you grant them to, per-site and revocable in '
                'Settings. The microphone is used only by a website you '
                'allow it for.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'search',
          title: 'Search and encrypted DNS',
          paragraphs: [
            'Searches you submit go to the search engine you have chosen '
                '(DuckDuckGo by default), under that engine\'s privacy '
                'policy. Network search suggestions are off by default; '
                'if you turn them on, what you type in the address bar is '
                'sent to your search engine\'s suggestion endpoint as you '
                'type. On-device suggestions from your own history and '
                'bookmarks never leave the device and are never shown in '
                'private or Tor tabs.',
            'Encrypted DNS (DNS-over-HTTPS) is on by default, using '
                'Cloudflare (mozilla.cloudflare-dns.com) unless you pick '
                'another provider, so Cloudflare receives the domain '
                'names your device looks up, protected from your local '
                'network and internet provider in transit. You can choose '
                'another provider (for example Quad9, Mullvad, AdGuard, '
                'NextDNS, Google, OpenDNS, or Wikimedia, or a custom '
                'HTTPS address) or turn encrypted DNS off in Settings > '
                'Privacy & Security. Tor tabs route through Tor instead.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'image',
          title: 'Site icons (favicons)',
          paragraphs: [
            'When a site in your shortcuts or history has no icon of '
                'its own, Oxide asks DuckDuckGo\'s icon service first, '
                'then Google\'s, sending only the site\'s hostname (for '
                'example example.com — no path, no page content), and '
                'caches the icon on your device. This never happens '
                'while Tor is on, and never for .onion, local/intranet, '
                'or IP-address hosts.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'cloud_sun',
          title: 'Home weather (opt-in)',
          paragraphs: [
            'Home weather is off unless you add a city. If you opt in, '
                'the city name you type is sent to Open-Meteo\'s '
                'geocoding service to find it, and that city\'s '
                'coordinates are then sent to Open-Meteo to fetch the '
                'forecast. No device location is used for weather, and '
                'turning weather off stops these requests.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'sync',
          title: 'Same-Wi-Fi sync and Send to Device',
          paragraphs: [
            'Sync works only between your own devices on the same Wi-Fi '
                'network, paired with a 24-word phrase and encrypted in '
                'transit. There is no sync server and no account: your '
                'bookmarks, history, passwords, or tabs never pass '
                'through Orin Developers or any cloud account. Devices '
                'on your local network may see that an Oxide device is '
                'offering to sync, but synced content is not readable '
                'without your phrase.',
            'Only the data types you leave switched on are exchanged, '
                'and tabs you send with Send to Device are delivered to '
                'your paired device at sync time. If you never pair a '
                'device, nothing syncs.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'languages',
          title: 'Translation',
          paragraphs: [
            'Google Translate is on by default on fresh installs. '
                'Nothing is sent to Google just because the setting is '
                'on: only when you tap Translate on a page is that '
                'page\'s text sent to Google, along with your IP address '
                'as part of the connection, under Google\'s privacy '
                'policy. Translation is never offered in private or Tor '
                'tabs. If you already used Oxide and turned Google '
                'Translate off, your stored choice is kept.',
            'The private alternative is Mozilla Bergamot: language '
                'packs download only when you tap to install one, and '
                'translation then happens entirely on your device — page '
                'text is never sent anywhere. You can switch Google '
                'Translate off in Settings at any time.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'extensions',
          title: 'uBlock Origin and extensions',
          paragraphs: [
            'uBlock Origin is on by default and is installed through '
                'Mozilla Add-ons (addons.mozilla.org), so Mozilla sees the '
                'install/update request and your IP address. Blocking '
                'itself happens locally on your device. You can turn '
                'uBlock Origin off or remove it anytime in Extensions & '
                'Add-ons; Oxide Shield then stands guard instead.',
            'Other extensions you install also come through Mozilla '
                'Add-ons unless you load them yourself. An extension can '
                'access page data according to the permissions you grant '
                'it, and each extension has its own privacy policy. Only '
                'install extensions you trust.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'filter',
          title: 'Filter lists and built-in modules',
          paragraphs: [
            'Oxide Shield downloads ad/tracker filter lists and '
                'phishing lists from their publishers (for example '
                'easylist.to, GitHub-hosted uBlock Origin/Brave lists, '
                'and the Phishing.Database project), updating daily by '
                'default. Those servers see your IP address and the list '
                'requested, not your browsing.',
            'Built-in modules run locally in standard tabs only. The '
                'SponsorBlock module is on by default and, on YouTube '
                'watch pages, sends only a short hash prefix of the '
                'video ID (never the full ID) to the SponsorBlock '
                'service (sponsor.ajay.app) to fetch skippable segments; '
                'turn it off in Extensions & Add-ons. Other built-in '
                'modules (dark mode, cookie-notice hiding, '
                'paywall-overlay hiding) are off by default and work '
                'entirely on-device.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'shield_lock',
          title: 'Optional safety checks',
          paragraphs: [
            'Password breach check: only when you tap to check, Oxide '
                'sends just the first 5 characters of each password\'s '
                'SHA-1 hash to Have I Been Pwned '
                '(api.pwnedpasswords.com) — never the password itself.',
            'VirusTotal download check: off by default, works only '
                'with your own VirusTotal API key, and sends only the '
                'downloaded file\'s SHA-256 hash — never the file. It '
                'is skipped for Tor downloads.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'onion_circuit',
          title: 'Tor',
          paragraphs: [
            'Tor is off unless you turn it on. Optional Tor prewarm '
                '(starting Tor in the background when Oxide opens) is '
                'also off by default, because your internet provider can '
                'see that your device is connecting to the Tor network, '
                'even though it cannot see what you browse through it.',
            'When Tor is on, your traffic is routed through Tor relays '
                'so websites see a Tor exit relay instead of your IP '
                'address, and .onion traffic fails closed if Tor is not '
                'connected. Tor is not a VPN, and it does not protect '
                'data you voluntarily give a website (for example, by '
                'logging in). Orin Developers operates no Tor relays '
                'and cannot see your Tor traffic.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'volume',
          title: 'Reader Listen',
          paragraphs: [
            'Reader “Listen” reads articles aloud using your phone\'s '
                'own text-to-speech engine, under that engine\'s terms. '
                'Oxide sends no audio or text to Orin Developers.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'trash',
          title: 'Deleting your data',
          paragraphs: [
            'Because your data lives on your device, you delete it '
                'there: clear browsing data or use Burn in Settings to '
                'remove history, cookies, and site data; delete saved '
                'passwords in the vault; and remove downloaded files '
                'from your device storage. Uninstalling Oxide removes '
                'the app\'s data from the device.',
            'Copies you synced to another of your devices stay on that '
                'device until you delete them there. Data a website, '
                'search engine, or other third party received under its '
                'own policy is controlled by that party.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'users',
          title: 'Children',
          paragraphs: [
            'Oxide Browser is a general-purpose browser with '
                'unrestricted web access and is not directed at '
                'children. Orin Developers does not knowingly '
                'collect personal data from anyone, including children, '
                'because Oxide collects no personal data at all.',
          ],
        ),
        const SizedBox(height: 14),
        const _Section(
          icon: 'file_text',
          title: 'Changes to this policy',
          paragraphs: [
            'If this policy changes, the updated version will be '
                'published on the policy web page and here in the app, '
                'with a new effective date. Material '
                'changes to how Oxide handles data will also be '
                'reflected in the relevant Settings screens, so the '
                'controls you see always match the policy you read.',
          ],
        ),
        const SizedBox(height: 14),
        _contact(context),
        const SizedBox(height: 18),
        Center(
          child: Text(
            'Made in Love with Pineapple 🍍',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              color: OxideColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Center(
          child: Text(
            '© 2026 Orin Developers',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 12,
              color: OxideColors.textMuted,
            ),
          ),
        ),
      ],
    );
  }

  Widget _hero(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
      decoration: OxideGlass.cardDecoration(context, radius: 14),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: OxideColors.accentTint,
              shape: BoxShape.circle,
            ),
            child: OxideIcon(
              'shield_check',
              size: 28,
              color: OxideColors.accentPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Your browsing stays on your device.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              height: 24 / 18,
              color: OxideColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Oxide Browser by Orin Developers — no telemetry, no accounts, '
            'no server sync. The few exceptions are named below.',
            textAlign: TextAlign.center,
            style: OxideTypography.body,
          ),
        ],
      ),
    );
  }

  Widget _contact(BuildContext context) {
    return CardBlock(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
          child: Row(
            children: [
              OxideIcon('info', size: 20, color: OxideColors.accentPrimary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Contact',
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
          child: Text(
            'Questions about this policy or about privacy in Oxide '
            'Browser? Email Orin Developers at:',
            style: _bodyStyle,
          ),
        ),
        ActionRow(
          title: contactEmail,
          subtitle: 'Tap to copy',
          iconName: 'copy',
          iconColor: OxideColors.accentPrimary,
          trailing: const SizedBox.shrink(),
          onTap: () async {
            await Clipboard.setData(const ClipboardData(text: contactEmail));
            if (context.mounted) {
              OxideToast.show(context, 'Email address copied');
            }
          },
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

TextStyle get _bodyStyle => TextStyle(
  fontFamily: OxideTypography.ui,
  fontSize: 14,
  fontWeight: FontWeight.w400,
  height: 1.55,
  color: OxideColors.textSecondary,
);

/// One policy section: accent Lucide icon + heading inside a standard
/// settings card, body paragraphs and/or accent-bulleted lines.
class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    this.paragraphs = const [],
    this.bullets = const [],
  });

  final String icon;
  final String title;
  final List<String> paragraphs;
  final List<String> bullets;

  @override
  Widget build(BuildContext context) {
    return CardBlock(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 2),
          child: Row(
            children: [
              OxideIcon(icon, size: 20, color: OxideColors.accentPrimary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final paragraph in paragraphs)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
            child: Text(paragraph, style: _bodyStyle),
          ),
        for (final bullet in bullets)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: OxideColors.accentPrimary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(bullet, style: _bodyStyle)),
              ],
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }
}
