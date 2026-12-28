"use strict";
/* Oxide onboarding is NATIVE chrome UI now (build/autoconfig/
   oxide-onboarding.js): a first-run overlay injected into the browser
   window by the AutoConfig layer — no tab, no URL, no HTML page.
   This extension slice is a fallback only and is deliberately NOT in
   the first-run path: nothing here opens onboarding.html on install,
   update or startup. Re-run setup via oxide://welcome (native overlay)
   or Settings > About > Run setup again (resets oxide.onboarding.done).
   The page remains only so old links do not break in dev builds. */
