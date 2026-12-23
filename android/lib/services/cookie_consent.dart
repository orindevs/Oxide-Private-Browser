import 'dart:convert';

import 'page_guard.dart';

import '../models/settings_model.dart';
import 'site_policy.dart';

/// Cookie-consent auto-reject (Shield toggle, local rules only).
/// When on, a document-start script looks for a consent banner's
/// reject / necessary-only control and clicks it. It NEVER clicks
/// accept-all, agree, OK or a settings/manage control: the generic matcher
/// only fires on reject-shaped labels inside a consent-shaped container,
/// and any label that also reads as acceptance is refused outright.
/// No network, no remote rule lists; per-site exceptions live in the
/// existing site overrides (`cookieConsent: allow` = leave this site's
/// banner alone, `block` = auto-reject even when the global toggle is off).

/// Whether auto-reject runs for [host]: per-site override first, else global.
bool cookieAutoRejectFor(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'cookieConsent');
  if (o == 'allow') return false; // exception: never auto-answer here
  if (o == 'block') return true;
  return s.cookieAutoReject;
}

/// Known CMP reject controls (local, hand-written selectors). Each is a
/// documented "reject all / continue without agreeing" button, never accept.
const List<String> kCookieRejectSelectors = [
  '#onetrust-reject-all-handler', // OneTrust
  '#CybotCookiebotDialogBodyButtonDecline', // Cookiebot
  '#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll', // Cookiebot (levels)
  '#didomi-notice-disagree-button', // Didomi
  '.didomi-continue-without-agreeing', // Didomi
  '#tarteaucitronAllDenied2', // tarteaucitron
  '.cc-btn.cc-deny', // CookieConsent (Osano)
  '#cookiescript_reject', // CookieScript
  '[data-testid="uc-deny-all-button"]', // Usercentrics
  '#usercentrics-root [data-testid="uc-deny-all-button"]',
  '#sp-cc-reject-all', // Sourcepoint (common id)
  '.fc-cta-do-not-consent', // Google Funding Choices
  '#rejectAllButton', // generic CMP id
  '#reject-all-cookies',
  '.reject-all-cookies',
];

/// Reject-shaped button labels (normalised: lower-case, punctuation trimmed).
/// Anchored phrases only — a bare "no" or "close" never matches.
const List<String> kCookieRejectLabels = [
  'reject all',
  'reject cookies',
  'reject all cookies',
  'reject',
  'decline all',
  'decline cookies',
  'decline',
  'refuse all',
  'refuse cookies',
  'only necessary',
  'necessary only',
  'essential only',
  'only essential',
  'only essential cookies',
  'accept only necessary',
  'accept only essential',
  'continue without accepting',
  'continue without agreeing',
  'disagree',
  'do not consent',
  'deny all',
  // A few common locales (local list, no downloads).
  'alle ablehnen',
  'nur notwendige',
  'nur erforderliche',
  'tout refuser',
  'refuser tout',
  'uniquement nécessaires',
  'rechazar todo',
  'rechazar todas',
  'solo necesarias',
  'rifiuta tutto',
  'solo necessari',
  'alles weigeren',
  'alleen noodzakelijk',
  'rejeitar tudo',
  'apenas necessários',
];

/// Labels that must never be clicked, even if a reject word also appears
/// (e.g. "Reject and accept partners" or an accept button beside reject).
const List<String> kCookieAcceptWords = [
  'accept all',
  'accept cookies',
  'allow all',
  'agree',
  'i agree',
  'got it',
  'ok',
  'allow cookies',
  'accept',
  'allow',
  'consent',
  'alle akzeptieren',
  'tout accepter',
  'aceptar todo',
  'accetta tutto',
];

/// Document-start script. Empty when the global toggle is off AND no site
/// forces it on, so the common off case costs nothing.
String cookieConsentScript(SettingsState s) {
  final overrides = SitePolicySnapshot.parseOverrides(s.siteOverridesJson);
  final forced = <String, String>{
    for (final e in overrides.entries)
      if (e.value['cookieConsent'] != null) e.key: e.value['cookieConsent']!,
  };
  if (!s.cookieAutoReject && !forced.values.contains('block')) return '';
  final config = jsonEncode({
    'global': s.cookieAutoReject,
    'sites': forced,
    'selectors': kCookieRejectSelectors,
    'labels': kCookieRejectLabels,
    'acceptWords': kCookieAcceptWords,
    'suffixes': kKnownPublicSuffixes.toList(),
  });
  return '''
(function(){
  if (window['${pageGuardName('ccr')}']) return;
  Object.defineProperty(window, '${pageGuardName('ccr')}', {value: true});
  var C = $config;
  function enabledHere(){
    var h = (location.hostname || '').toLowerCase().replace(/\\.+\$/, '');
    var labels = h ? h.split('.') : [];
    var suffixLabels = 1;
    for (var n = labels.length; n >= 2; n--) {
      if (C.suffixes.indexOf(labels.slice(labels.length - n).join('.')) >= 0) { suffixLabels = n; break; }
    }
    var minLabels = Math.min(labels.length, suffixLabels + 1);
    while (labels.length >= minLabels && labels.length > 0) {
      var candidate = labels.join('.');
      if (C.sites[candidate] !== undefined) return C.sites[candidate] === 'block';
      labels = labels.slice(1);
    }
    return C.global;
  }
  if (!enabledHere()) return;
  var clicked = false;
  var attempts = 0;
  function visible(el){
    if (!el || el.disabled) return false;
    var r = el.getBoundingClientRect();
    if (r.width === 0 || r.height === 0) return false;
    var cs = getComputedStyle(el);
    return cs.display !== 'none' && cs.visibility !== 'hidden';
  }
  function norm(text){
    return (text || '').toLowerCase().replace(/\\s+/g, ' ').replace(/^[\\s.!:;]+|[\\s.!:;]+\$/g, '').trim();
  }
  function isAcceptLabel(label){
    for (var i = 0; i < C.acceptWords.length; i++) {
      var w = C.acceptWords[i];
      // "accept only necessary" is a reject label, handled before this check.
      if (label === w || label.indexOf(w + ' ') === 0) return true;
    }
    return false;
  }
  function isRejectLabel(label){
    if (!label || label.length > 60) return false;
    if (C.labels.indexOf(label) >= 0) return true;
    if (isAcceptLabel(label)) return false;
    return false;
  }
  function inConsentContainer(el){
    var node = el;
    for (var depth = 0; node && depth < 6; depth++, node = node.parentElement) {
      var tag = (node.id || '') + ' ' + (typeof node.className === 'string' ? node.className : '');
      if (/cookie|consent|gdpr|privacy|cmp|banner/i.test(tag)) return true;
      var role = node.getAttribute && node.getAttribute('role');
      if (role === 'dialog' || role === 'alertdialog') {
        if (/cookie|consent|privacy/i.test(node.textContent || '')) return true;
      }
    }
    return false;
  }
  function tryClick(el){
    if (!visible(el)) return false;
    clicked = true;
    try { el.click(); } catch (e) { clicked = false; return false; }
    return true;
  }
  function scan(){
    if (clicked || attempts++ > 40) return true;
    for (var i = 0; i < C.selectors.length; i++) {
      var el = null;
      try { el = document.querySelector(C.selectors[i]); } catch (e) {}
      if (el && tryClick(el)) return true;
    }
    var controls = document.querySelectorAll('button, a, [role="button"], input[type="button"], input[type="submit"]');
    for (var j = 0; j < controls.length; j++) {
      var c = controls[j];
      var label = norm(c.innerText || c.textContent || c.value || c.getAttribute('aria-label') || '');
      if (!isRejectLabel(label)) continue;
      if (!inConsentContainer(c)) continue;
      if (tryClick(c)) return true;
    }
    return false;
  }
  function start(){
    if (scan()) return;
    var pending = false;
    var observer = null;
    try {
      observer = new MutationObserver(function(){
        if (pending || clicked) return;
        pending = true;
        setTimeout(function(){
          pending = false;
          if (scan() && observer) observer.disconnect();
        }, 300);
      });
      observer.observe(document.documentElement, {childList: true, subtree: true});
    } catch (e) {}
    // Give up after 15 s: a late banner is the user's to answer, and a
    // forever-observer on every page would cost battery for nothing.
    setTimeout(function(){ if (observer) observer.disconnect(); }, 15000);
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start);
  } else { start(); }
})();
''';
}
