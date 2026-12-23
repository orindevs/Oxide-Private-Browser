Oxide filter lists (Phase 3.4)

oxide_baseline.txt  Bundled baseline (domain + URL rules) loaded from app assets.
User lists         Any *.txt placed in the app's filesDir/filters/ folder is loaded too.

Supported syntax: ||domain^ block rules, @@||domain^ exceptions, plain URL fragments.
Cosmetic (##) rules are ignored by the network engine.

"Force Update All Lists" reloads local lists only. No list is downloaded automatically,
so the app makes no filter-list requests.
