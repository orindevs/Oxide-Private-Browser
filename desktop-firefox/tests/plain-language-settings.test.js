/* Plain-language Settings (Qasim 2026-12-26): no technical/internal
   taglines. Visible copy only — code/comments/pref names in code are
   fine, so this bans exact user-facing phrases. */
const fs=require("fs"),path=require("path");
const root=path.join(__dirname,"..");
const native=fs.readFileSync(path.join(root,"build/autoconfig/oxide-native.js"),"utf8");
const onb=fs.readFileSync(path.join(root,"build/autoconfig/oxide-onboarding.js"),"utf8");
let pass=0,fail=0;const check=(n,c)=>{console.log((c?"PASS ":"FAIL ")+n);c?pass++:fail++;};
const banned=["like Android","same as Android","Android-matched","Android list",
 "real engine protection prefs","writes a real pref","where the engine allows",
 "engine password manager","Engine autofill","Engine address autofill",
 "lets the engine offer","Engine unloads","in the engine","engine store",
 "stock build","branded build","fork build","Gecko ESR",
 "fail closed","fails closed","fetch-on-tap","encrypted blob",
 "no telemetry","uBlock Origin lists", // Bergamot/adblock-rust stay only as licence names in About
 "Strip tracking URL parameters","WebRTC IP protection","DNS-over-HTTPS provider",
 "JIT/WebAssembly","Fingerprint presets and surfaces",
 "snapshot first","Import passphrase",
 "profile found on this device","Import found profiles","export bookmarks as HTML",
 "NAS / self-hosted","docs/SYNC-SERVER.md","24-word sync chain",
 "Burn Session on Exit","Password provider",
 "Separate engine for Private","DNS prefetch","Speculative connections",
 "Content processes","Hardware acceleration","GPU video decoding",
 "Translate engine","Parallel download segments","VirusTotal API key",
 "Automatic proxy configuration (PAC)","root certificates","Updates channel",
 "Notify-only","client certificates","default-apps settings",
 "Email links (mailto:)","does not match the signed manifest","unsigned files",".xpi file",
 "Allow access to file URLs","Domain registration (WHOIS)","Browser engine",
 "Vault is locked here","Shred on close","Name servers","DNSSEC:",
 "Independent index","Open metasearch","Pitch black, OLED",
 "same list as Android","in this build","this build cannot"];
for(const b of banned) check("no visible: "+b,!native.includes(b)&&!onb.includes(b));
check("plain replacements present",
  ["Shields up, everywhere","Remove tracking codes from links",
   "Video-call address privacy","Private site-address lookup",
   "Your own home server","Choose where passwords live",
   "Download in parts","Update type","Who owns this site",
   "No account, nothing sent home"].every(x=>native.includes(x)||onb.includes(x)));
console.log(`\nplain-language-settings: ${pass} passed, ${fail} failed`);
process.exit(fail?1:0);
