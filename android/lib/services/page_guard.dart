// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:math';

/// Names for the "already ran" markers page scripts leave on `window`.
/// A fixed, guessable name would tell any site that Oxide is present,
/// so each app launch picks a random suffix. The marker is still an
/// own property a determined site could notice, but it no longer
/// names the browser.
final String _suffix = () {
  final r = Random.secure();
  return List.generate(
    12,
    (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[r.nextInt(36)],
  ).join();
}();

String pageGuardName(String base) => '__${base}_$_suffix';
