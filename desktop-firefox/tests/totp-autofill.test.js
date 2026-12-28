// TOTP website autofill: field detection, background origin/unlock
// gates, secret never returned to the page.
const fs = require("fs"), path = require("path");
const D = require("../vault/otp-detect.js");
let n = 0;
const ok = (c, m) => { if (!c) throw new Error("FAIL " + m); n++; };

ok(D.isOtpField({ type: "text", autocomplete: "one-time-code" }), "autocomplete");
ok(D.isOtpField({ type: "text", name: "otp" }), "name otp");
ok(D.isOtpField({ type: "tel", id: "two-factor-code" }), "2fa id");
ok(D.isOtpField({ type: "text", ariaLabel: "Verification code" }), "aria");
ok(D.isOtpField({ type: "text", name: "code", inputMode: "numeric", maxLength: 6 }), "numeric code");
ok(!D.isOtpField({ type: "password", name: "otp" }), "password excluded");
ok(!D.isOtpField({ type: "text", autocomplete: "cc-csc", name: "cvc" }), "cvc excluded");
ok(!D.isOtpField({ type: "text", name: "username" }), "username excluded");
ok(!D.isOtpField({ type: "search", name: "code" }), "search excluded");
ok(!D.isOtpField({ type: "text", name: "coupon_code" }), "coupon excluded");
ok(!D.isOtpField({ type: "text", name: "otp", disabled: true }), "disabled");
const boxes = Array.from({ length: 6 }, (_, i) =>
  ({ type: "text", maxLength: 1, name: "otp-digit-" + i }));
ok(D.isSplitDigitGroup(boxes), "split digits");
ok(!D.isSplitDigitGroup(boxes.slice(0, 3)), "too few boxes");

const bg = fs.readFileSync(path.join(__dirname, "../vault/background.js"), "utf8");
ok(bg.includes('"content:totpMatches"'), "matches handler");
ok(bg.includes('"content:totpFill"'), "fill handler");
const fill = bg.slice(bg.indexOf('"content:totpFill"'),
  bg.indexOf('"content:unlock"'));
ok(fill.includes("requireUnlocked()"), "unlock gate");
ok(fill.includes("matchesOrigin"), "origin gate");
ok(fill.includes("incognito"), "private gate");
ok(!/secret/.test(fill.replace(/never the secret/g, "")), "no secret returned");
const content = fs.readFileSync(path.join(__dirname, "../vault/content.js"), "utf8");
ok(content.includes("content:totpFill"), "content asks on tap");
ok(!/totpFill[\s\S]{0,200}submit/.test(content), "never submits");
ok(content.includes("Fill 2FA code"), "prompt copy");
const manifest = JSON.parse(fs.readFileSync(
  path.join(__dirname, "../vault/manifest.json"), "utf8"));
ok(manifest.content_scripts[0].js[0] === "otp-detect.js", "detector loaded first");
console.log("totp-autofill " + n + "/" + n + " pass");
