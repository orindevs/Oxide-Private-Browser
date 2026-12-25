import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// One icon set for the whole app: Lucide. The only custom SVG left is the Oxide brand mark,
/// which is drawn with its own colours. [name] is a short key such as 'home' or 'tabs'.
class OxideIcon extends StatelessWidget {
  final String name;
  final double size;
  final Color? color;

  const OxideIcon(this.name, {super.key, this.size = 24, this.color});

  /// Every name the app uses, mapped to a Lucide icon.
  static const Map<String, IconData> lucide = {
    // Downloads manager
    'image': LucideIcons.image,
    'film': LucideIcons.film,
    'music': LucideIcons.music,
    'file': LucideIcons.file,
    'package': LucideIcons.package,
    'pause': LucideIcons.pause,
    'play': LucideIcons.play,
    'hash': LucideIcons.hash,
    'clock': LucideIcons.clock,
    'gauge': LucideIcons.gauge,
    'hard_drive': LucideIcons.hardDrive,
    'arrow_down_to_line': LucideIcons.arrowDownToLine,
    'alert_circle': LucideIcons.circleAlert,
    'filter': LucideIcons.filter,
    'link': LucideIcons.link,
    'list': LucideIcons.list,
    'sliders': LucideIcons.sliders,
    'folder': LucideIcons.folder,
    'a11y': LucideIcons.accessibility,
    'arrow_up_right': LucideIcons.arrowUpRight,
    'layout_grid': LucideIcons.layoutGrid,
    'split_view': LucideIcons.columns2,
    'timer': LucideIcons.timer,
    'house': LucideIcons.house,
    'move_horizontal': LucideIcons.moveHorizontal,
    'move_vertical': LucideIcons.moveVertical,
    'grip': LucideIcons.gripVertical,
    'arrow_left_right': LucideIcons.arrowLeftRight,
    'rotate_cw': LucideIcons.rotateCw,
    'external_link': LucideIcons.externalLink,
    'layers': LucideIcons.layers,
    'qr_code': LucideIcons.qrCode,
    'back': LucideIcons.arrowLeft,
    'mask': LucideIcons.venetianMask,
    'block': LucideIcons.ban,
    'bookmark': LucideIcons.bookmark,
    'burn_flame': LucideIcons.flame,
    'ghost': LucideIcons.ghost,
    'zap': LucideIcons.zap,
    'check': LucideIcons.check,
    'check_circle': LucideIcons.circleCheck,
    'chevron_down': LucideIcons.chevronDown,
    'chevron_right': LucideIcons.chevronRight,
    'chevron_left': LucideIcons.chevronLeft,
    'chevron_up': LucideIcons.chevronUp,
    'clipboard': LucideIcons.clipboard,
    'close': LucideIcons.x,
    'code': LucideIcons.code,
    'copy': LucideIcons.copy,
    'desktop': LucideIcons.monitor,
    'download': LucideIcons.download,
    'upload': LucideIcons.upload,
    'wand': LucideIcons.wandSparkles,
    'file_text': LucideIcons.fileText,
    'ban': LucideIcons.ban,
    'edit': LucideIcons.pencil,
    'extensions': LucideIcons.puzzle,
    'eye': LucideIcons.eye,
    'eye_off': LucideIcons.eyeOff,
    'find': LucideIcons.textSearch,
    'fingerprint': LucideIcons.fingerprint,
    'fingerprint_off': LucideIcons.circleOff,
    'forward': LucideIcons.arrowRight,
    'git_fork': LucideIcons.gitFork,
    'globe': LucideIcons.globe,
    'mail': LucideIcons.mail,
    'wifi_off': LucideIcons.wifiOff,
    'history': LucideIcons.history,
    'home': LucideIcons.house,
    'incognito_glasses': LucideIcons.glasses,
    'info': LucideIcons.info,
    'key': LucideIcons.keyRound,
    'lock': LucideIcons.lock,
    'camera': LucideIcons.camera,
    'mic': LucideIcons.mic,
    'bell': LucideIcons.bell,
    'radio': LucideIcons.radio,
    'app_window': LucideIcons.appWindow,
    'circle_play': LucideIcons.circlePlay,
    'briefcase': LucideIcons.briefcase,
    'user': LucideIcons.user,
    'shopping_bag': LucideIcons.shoppingBag,
    'landmark': LucideIcons.landmark,
    'users': LucideIcons.users,
    'gamepad_2': LucideIcons.gamepad2,
    'plane': LucideIcons.plane,
    'heart': LucideIcons.heart,
    'eraser': LucideIcons.eraser,
    'map_pin': LucideIcons.mapPin, // Spoofed location
    'lock_open': LucideIcons.lockOpen,
    'more_vert': LucideIcons.ellipsisVertical,
    'onion_circuit': LucideIcons.waypoints,
    'oxide_shield': LucideIcons.shieldCheck,
    'palette': LucideIcons.palette,
    'pin': LucideIcons.pin,
    'plus': LucideIcons.plus,
    'print': LucideIcons.printer,
    'qr': LucideIcons.qrCode,
    'reader': LucideIcons.bookOpen,
    'refresh': LucideIcons.rotateCw,
    'search': LucideIcons.search,
    'settings': LucideIcons.settings,
    'share': LucideIcons.share2,
    'send': LucideIcons.send,
    'shield_check': LucideIcons.shieldCheck,
    'shield_lock': LucideIcons.shieldCheck,
    'shield_off': LucideIcons.shieldOff,
    'star': LucideIcons.star,
    'star_filled': LucideIcons.star,
    'star_small': LucideIcons.star,
    'sync': LucideIcons.refreshCw,
    'tabs': LucideIcons.layers,
    'trash': LucideIcons.trash2,
    'tune': LucideIcons.slidersHorizontal,
    // Recently added feature surfaces: one distinct icon each, never a
    // reused 'history'/'lock'/'reader' stand-in.
    'rss': LucideIcons.rss,
    'languages': LucideIcons.languages,
    'archive': LucideIcons.archive,
    'credit_card': LucideIcons.creditCard,
    'book_marked': LucideIcons.bookMarked,
    'triangle_alert': LucideIcons.triangleAlert,
    'volume': LucideIcons.volume2,
    'stop': LucideIcons.square,
    // Concept Home
    'compass': LucideIcons.compass,
    'moon': LucideIcons.moon,
    'sun': LucideIcons.sun,
    'shuffle': LucideIcons.shuffle,
    'skip_back': LucideIcons.skipBack,
    'skip_forward': LucideIcons.skipForward,
    'target': LucideIcons.target,
    'more_horiz': LucideIcons.ellipsis,
    'arrow_right': LucideIcons.arrowRight,
    'list_music': LucideIcons.listMusic,
    // Shield sheet Site controls + Boosts
    'braces': LucideIcons.braces,
    'cookie': LucideIcons.cookie,
    'shredder': LucideIcons.shredder,
    'a_large_small': LucideIcons.aLargeSmall,
    'panel_top': LucideIcons.panelTop,
    'mouse_pointer_click': LucideIcons.mousePointerClick,
    'message_square_off': LucideIcons.messageSquareOff,
    'type': LucideIcons.type,
    // Weather conditions (Open-Meteo WMO codes)
    'cloud': LucideIcons.cloud,
    'cloud_sun': LucideIcons.cloudSun,
    'cloud_fog': LucideIcons.cloudFog,
    'cloud_drizzle': LucideIcons.cloudDrizzle,
    'cloud_rain': LucideIcons.cloudRain,
    'cloud_snow': LucideIcons.cloudSnow,
    'cloud_lightning': LucideIcons.cloudLightning,
  };

  /// Glyphs that point along the reading direction. In RTL they mirror, so
  /// "back" points right and a row chevron points left, matching the
  /// platform convention. Symmetric/vertical glyphs never flip.
  static const Set<String> _directional = {
    'back',
    'forward',
    'chevron_right',
    'chevron_left',
    'arrow_up_right',
  };

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      lucide[name] ?? LucideIcons.circle,
      size: size,
      color: color,
    );
    if (!_directional.contains(name) ||
        Directionality.maybeOf(context) != TextDirection.rtl) {
      return icon;
    }
    return Transform.scale(scaleX: -1, child: icon);
  }
}
