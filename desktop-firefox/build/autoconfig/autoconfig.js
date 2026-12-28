// Oxide AutoConfig loader -- install as <install>/defaults/pref/autoconfig.js
// with oxide.cfg beside the binary (<install>/oxide.cfg). This is what
// makes Oxide Settings pages read oxide://settings/... (and Home/
// History/etc. show an empty bar) instead of moz-extension://<uuid>/
// library.html (see oxide.cfg). In the branded
// fork this ships in the package; it is not a user profile file.
pref("general.config.filename", "oxide.cfg");
pref("general.config.obscure_value", 0);
pref("general.config.sandbox_enabled", false);
