// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:math';

/// Names for the "already ran" markers page scripts leave on `window`.
///
/// A fixed, guessable name would tell any site that Oxide is present,
/// and one per-launch name shared by every site is a cross-site linking
/// identifier: colluding sites (or a common tracker) can read
/// `Object.getOwnPropertyNames(window)`, extract the suffix, and link
/// standard, private and onion visits within a launch.
///
/// So the name is derived in the page, per origin: [pageGuardJs]
/// returns a JS expression hashing a per-launch secret salt with the
/// script base and `location` origin. The same origin re-injecting the
/// same script computes the same name (the guard still works), while
/// different origins get unlinkable names and the salt itself never
/// appears as a window property. Residual: the same origin in a
/// standard and a private tab computes the same name — the page script
/// has no tab-kind signal to mix in.
final String _salt = () {
  final r = Random.secure();
  return List.generate(
    16,
    (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[r.nextInt(36)],
  ).join();
}();

/// JS expression evaluating to this script's guard property name for
/// the current origin. Embed unquoted: `window[${pageGuardJs('af')}]`.
String pageGuardJs(String base) =>
    "(function(){var s='$_salt:$base:'+(location.protocol||'')+'//'+"
    "(location.host||'');var a=2166136261,b=5381;"
    "for(var i=0;i<s.length;i++){var c=s.charCodeAt(i);"
    "a=Math.imul(a^c,16777619);b=(Math.imul(b,33)^c)|0;}"
    "return '__${base}_'+(a>>>0).toString(36)+(b>>>0).toString(36);})()";
