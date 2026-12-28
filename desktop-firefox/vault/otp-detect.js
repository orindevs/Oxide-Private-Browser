"use strict";
/* Oxide OTP field detection — shared by desktop content script and
   unit tests. Pure: takes plain field descriptors, returns true when
   a field is asking for a one-time / 2FA code. Never sees secrets. */
(function (root, factory) {
  const api = factory();
  if (typeof module !== "undefined" && module.exports) module.exports = api;
  else root.OxideOtpDetect = api;
})(typeof self !== "undefined" ? self : this, function () {
  const STRONG = /(^|[^a-z])(otp|totp|2fa|mfa)([^a-z]|$)|one[-_ ]?time|two[-_ ]?factor|authenticator|verification[-_ ]?code|security[-_ ]?code|auth[-_ ]?code|login[-_ ]?code|confirmation[-_ ]?code/;
  const EXCLUDE = /cc-|card|cvc|cvv|expir|postal|zip|phone|tel(?!.*code)|search|user|email|password|passwd|coupon|promo|gift|pin[-_ ]?code.*card/;
  function isOtpField(f) {
    if (!f) return false;
    const type = String(f.type || "text").toLowerCase();
    if (!["text", "tel", "number", ""].includes(type)) return false;
    if (f.disabled || f.readOnly) return false;
    const ac = String(f.autocomplete || "").toLowerCase();
    if (ac.split(/\s+/).includes("one-time-code")) return true;
    if (/^(username|email|current-password|new-password|cc-|tel|name|address|postal-code|off)$/.test(ac.trim()))
      return false;
    const hay = [f.name, f.id, f.placeholder, f.ariaLabel, f.label]
      .map((s) => String(s || "").toLowerCase()).join(" ");
    if (EXCLUDE.test(hay) && !STRONG.test(hay)) return false;
    if (STRONG.test(hay)) return true;
    // Numeric short field labelled just "code"
    const max = Number(f.maxLength) || 0;
    const numeric = String(f.inputMode || "").toLowerCase() === "numeric" ||
      String(f.pattern || "").includes("[0-9]") || type === "number";
    if (numeric && max >= 4 && max <= 8 && /(^|[^a-z])code([^a-z]|$)/.test(hay))
      return true;
    return false;
  }
  // Split-digit boxes: 4-8 single-char numeric inputs in one form.
  function isSplitDigitGroup(fields) {
    const boxes = (fields || []).filter((f) => f &&
      ["text", "tel", "number", ""].includes(String(f.type || "text").toLowerCase()) &&
      !f.disabled && Number(f.maxLength) === 1);
    if (boxes.length < 4 || boxes.length > 8) return false;
    const hay = boxes.map((f) => [f.name, f.id, f.ariaLabel, f.label]
      .join(" ")).join(" ").toLowerCase();
    return STRONG.test(hay) || /code|digit/.test(hay) ||
      boxes.some((f) => String(f.autocomplete || "").includes("one-time-code"));
  }
  return { isOtpField, isSplitDigitGroup };
});
