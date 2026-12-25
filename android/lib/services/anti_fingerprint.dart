// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import '../models/settings_model.dart';
import 'identity_shield.dart';
import 'page_guard.dart';

/// Identity Shield configuration and JavaScript payload builder.
/// The payload runs at page start in the page's own world; each mocked
/// surface is its own switch. Cookies, IP address, network details and
/// mouse movement are never mocked.
class AntiFingerprintConfig {
  final bool enabled;
  final bool canvas;
  final bool webgl;
  final bool audio;
  final bool fonts;
  final bool hardware;
  final bool timezone;
  final bool deviceModel;
  final IdentityDevice device;
  final String uaStyle;
  final bool screen;
  final int screenWidth;
  final int screenHeight;
  final double screenDpr;
  final bool language;
  final IdentityLanguage identityLanguage;
  final bool battery;
  final bool hideExtensions;
  final bool navigatorDetails;
  final bool mediaDevices;
  final bool speechVoices;

  /// 'balanced', 'maximum' or 'custom'. Maximum also turns on the
  /// engine's native fingerprinting targets, which cover background
  /// workers that page scripts cannot reach.
  final String preset;

  const AntiFingerprintConfig({
    this.enabled = true,
    this.canvas = true,
    this.webgl = true,
    this.audio = true,
    this.fonts = true,
    this.hardware = true,
    this.timezone = false,
    this.deviceModel = true,
    this.device = const IdentityDevice(
      id: 'pixel_8',
      label: 'Google Pixel 8',
      model: 'Pixel 8',
      androidVersion: '14',
      screenWidth: 412,
      screenHeight: 915,
      devicePixelRatio: 2.625,
      cores: 8,
      memoryGb: 8,
      webglVendor: 'Google Inc. (ARM)',
      webglRenderer: 'ANGLE (ARM, Mali-G715, OpenGL ES 3.2)',
    ),
    this.uaStyle = 'firefox',
    this.screen = true,
    this.screenWidth = 0,
    this.screenHeight = 0,
    this.screenDpr = 0,
    this.language = false,
    this.identityLanguage = const IdentityLanguage(
      'en-US',
      'English (United States)',
    ),
    this.battery = true,
    this.hideExtensions = true,
    this.navigatorDetails = true,
    this.mediaDevices = false,
    this.speechVoices = false,
    this.preset = 'balanced',
  });

  factory AntiFingerprintConfig.fromSettings(SettingsState s) =>
      AntiFingerprintConfig(
        enabled: s.antiFingerprinting,
        canvas: s.fpCanvasNoise,
        webgl: s.fpWebglSpoof,
        audio: s.fpAudioNoise,
        fonts: s.fpFontProtection,
        hardware: s.fpHardwareNormalize,
        timezone: s.fpTimezoneUtc || s.fingerprintStrict,
        deviceModel: s.fpDeviceModel,
        device: identityDeviceById(s.identityDeviceId),
        uaStyle: s.identityUaStyle,
        screen: s.fpScreen,
        screenWidth: s.identityScreenWidth,
        screenHeight: s.identityScreenHeight,
        screenDpr: s.identityScreenDpr,
        language: s.fpLanguage,
        identityLanguage: identityLanguageByCode(s.identityLanguage),
        battery: s.fpBattery,
        hideExtensions: s.fpHideExtensions,
        navigatorDetails: s.fpNavigator,
        mediaDevices: s.fpMediaDevices,
        speechVoices: s.fpSpeechVoices,
        preset: s.identityPreset,
      );

  int get resolvedScreenWidth =>
      screenWidth > 0 ? screenWidth : device.screenWidth;
  int get resolvedScreenHeight =>
      screenHeight > 0 ? screenHeight : device.screenHeight;
  double get resolvedScreenDpr =>
      screenDpr > 0 ? screenDpr : device.devicePixelRatio;

  /// Browser identity for the native side, or null to keep the real
  /// one. Null when the shield or the device switch is off.
  String? get userAgentOverride {
    if (!enabled || !deviceModel) return null;
    return uaStyle == 'chrome'
        ? device.chromeUserAgent(kIdentityChromeVersion)
        : device.firefoxUserAgent(kIdentityGeckoVersion);
  }

  /// Languages for the native side (Accept-Language), or null to keep
  /// the phone's own.
  List<String>? get nativeLocales =>
      enabled && language ? identityLanguage.languages : null;

  /// Native fingerprinting-protection targets for the engine, or null
  /// to leave the engine default. Maximum uses every target except
  /// the locale one, so the chosen language still wins.
  ///
  /// Below maximum, the targets matching the page-world mocks that a
  /// Dedicated Worker could otherwise read straight past are enabled
  /// whenever those mocks are on: JSDateTimeUTC for the timezone mock
  /// (and whenever Tor is connected, so onion/Tor workers report UTC
  /// like the page script makes the page do) and
  /// NavigatorHWConcurrency for the hardware mock. Page scripts do
  /// not run in worker realms; native targets do. Language needs no
  /// target: [nativeLocales] sets the engine locale workers inherit,
  /// and JSLocale would override the user's chosen language.
  String? nativeFppOverrides({bool torConnected = false}) {
    if (!enabled && !torConnected) return '';
    if (enabled && preset == 'maximum') return '+AllTargets,-JSLocale';
    final targets = <String>[
      if (torConnected || (enabled && timezone)) '+JSDateTimeUTC',
      if (enabled && hardware) '+NavigatorHWConcurrency',
    ];
    return targets.isEmpty ? null : targets.join(',');
  }

  /// Onion tabs always show UTC time.
  String scriptFor({required bool onion}) {
    final b = StringBuffer(_header);
    if (canvas) b.writeln(_canvas);
    if (webgl) b.writeln(_webglScript());
    if (audio) b.writeln(_audio);
    if (fonts) b.writeln(_fonts);
    if (hardware) b.writeln(_hardwareScript());
    if (deviceModel) b.writeln(_deviceScript());
    if (screen) b.writeln(_screenScript());
    if (language) b.writeln(_languageScript());
    if (battery) b.writeln(_batteryScript());
    if (navigatorDetails) b.writeln(_navigatorScript());
    if (hideExtensions) b.writeln(_hideExtensions);
    if (mediaDevices) b.writeln(_mediaDevices);
    if (speechVoices) b.writeln(_speechVoices);
    if (timezone || onion) b.writeln(_timezone);
    b.writeln(_footer);
    return b.toString();
  }

  static String get _header =>
      '''
(function(){
  if (window[${pageGuardJs('af')}]) return;
  Object.defineProperty(window, ${pageGuardJs('af')}, {value: true});
  function safe(f){ try { f(); } catch (e) {} }
  var seed = (Math.random() * 2147483647) | 0;
  function rnd(){ seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed / 0x7fffffff; }
''';

  static const String _canvas = r'''
  safe(function(){
    // Stable noise for this page: the same pixel always gets the same offset, so repeated
    // reads cannot be averaged back to the clean value, but the hash differs per page load.
    function noise(d){
      for (var i = 0; i < d.data.length; i += 4 * 61) {
        var x = (seed ^ Math.imul(i + 1, 2654435761)) >>> 0;
        d.data[i] = d.data[i] + (x % 3) - 1;
      }
      return d;
    }
    var origGet = CanvasRenderingContext2D.prototype.getImageData;
    CanvasRenderingContext2D.prototype.getImageData = function(){
      return noise(origGet.apply(this, arguments));
    };
    if (window.OffscreenCanvasRenderingContext2D) {
      var origOffGet = OffscreenCanvasRenderingContext2D.prototype.getImageData;
      OffscreenCanvasRenderingContext2D.prototype.getImageData = function(){
        return noise(origOffGet.apply(this, arguments));
      };
    }
    // toDataURL/toBlob do not route through the JS-visible getImageData, so noise a copy.
    // A tainted or zero-size canvas falls back to the original, which throws as it should.
    function noisedCopy(src){
      try {
        if (!src.width || !src.height || typeof document === 'undefined') return null;
        var c = document.createElement('canvas');
        c.width = src.width; c.height = src.height;
        var ctx = c.getContext('2d');
        if (!ctx) return null;
        ctx.drawImage(src, 0, 0);
        var d = origGet.call(ctx, 0, 0, c.width, c.height);
        ctx.putImageData(noise(d), 0, 0);
        return c;
      } catch (e) { return null; }
    }
    if (window.HTMLCanvasElement) {
      var origToDataURL = HTMLCanvasElement.prototype.toDataURL;
      HTMLCanvasElement.prototype.toDataURL = function(){
        return origToDataURL.apply(noisedCopy(this) || this, arguments);
      };
      var origToBlob = HTMLCanvasElement.prototype.toBlob;
      if (origToBlob) {
        HTMLCanvasElement.prototype.toBlob = function(){
          return origToBlob.apply(noisedCopy(this) || this, arguments);
        };
      }
    }
    if (window.OffscreenCanvas && OffscreenCanvas.prototype.convertToBlob) {
      var origConvert = OffscreenCanvas.prototype.convertToBlob;
      OffscreenCanvas.prototype.convertToBlob = function(){
        var c = (typeof origToBlob === 'function') ? noisedCopy(this) : null;
        if (!c) return origConvert.apply(this, arguments);
        var opts = arguments[0] || {};
        return new Promise(function(resolve){
          origToBlob.call(c, resolve, opts.type, opts.quality);
        });
      };
    }
    // WebGL readback is the other standard canvas-fingerprint path.
    function fixReadPixels(proto){
      if (!proto || !proto.readPixels) return;
      var origRead = proto.readPixels;
      proto.readPixels = function(){
        var r = origRead.apply(this, arguments);
        try {
          var px = arguments[6];
          if (px && px.length && px.BYTES_PER_ELEMENT) {
            var step = px.BYTES_PER_ELEMENT === 1 ? 1 : 0.001;
            for (var i = 0; i < px.length; i += 4 * 61) {
              var x = (seed ^ Math.imul(i + 1, 2654435761)) >>> 0;
              px[i] = px[i] + ((x % 3) - 1) * step;
            }
          }
        } catch (e) {}
        return r;
      };
    }
    if (window.WebGLRenderingContext) fixReadPixels(WebGLRenderingContext.prototype);
    if (window.WebGL2RenderingContext) fixReadPixels(WebGL2RenderingContext.prototype);
  });
''';

  String _webglScript() {
    // The renderer matches the chosen phone. A desktop graphics card
    // on a phone identity would contradict itself and stand out more
    // than the real value.
    final chrome = uaStyle == 'chrome';
    final vendor = !deviceModel
        ? (chrome ? 'Google Inc. (Qualcomm)' : 'Qualcomm')
        : (chrome ? device.webglVendor : device.firefoxWebglVendor);
    final renderer = !deviceModel
        ? (chrome
              ? 'ANGLE (Qualcomm, Adreno (TM) 730, OpenGL ES 3.2)'
              : 'Adreno (TM) 730')
        : (chrome ? device.webglRenderer : device.firefoxWebglRenderer);
    return '''
  safe(function(){
    var VENDOR = ${jsonEncode(vendor)}, RENDERER = ${jsonEncode(renderer)};
    var fix = function(proto, is2){
      var gp = proto.getParameter;
      proto.getParameter = function(p){
        if (p === 37445) return VENDOR;
        if (p === 37446) return RENDERER;
        if (p === 7936) return 'Mozilla';
        if (p === 7937) return 'Mozilla';
        if (p === 7938) return is2 ? 'WebGL 2.0' : 'WebGL 1.0';
        if (p === 35724) return is2 ? 'WebGL GLSL ES 3.00' : 'WebGL GLSL ES 1.0';
        if (p === 3379 || p === 34024 || p === 34076) return 16384;
        if (p === 3386) return new Int32Array([16384, 16384]);
        if (p === 34921 || p === 34930) return 16;
        if (p === 35661) return 32;
        if (p === 33902) return new Float32Array([1, 1]);
        if (p === 33901) return new Float32Array([1, 1024]);
        return gp.call(this, p);
      };
      var gse = proto.getSupportedExtensions;
      if (gse) proto.getSupportedExtensions = function(){
        var list = gse.call(this) || [];
        // A short common list: the full extension list is a strong
        // fingerprint on its own. getExtension still works for the
        // ones pages actually use.
        var common = ['ANGLE_instanced_arrays','EXT_blend_minmax','EXT_color_buffer_half_float','EXT_float_blend','EXT_frag_depth','EXT_shader_texture_lod','EXT_texture_filter_anisotropic','OES_element_index_uint','OES_standard_derivatives','OES_texture_float','OES_texture_float_linear','OES_texture_half_float','OES_texture_half_float_linear','OES_vertex_array_object','WEBGL_color_buffer_float','WEBGL_compressed_texture_etc','WEBGL_compressed_texture_s3tc','WEBGL_debug_renderer_info','WEBGL_depth_texture','WEBGL_lose_context','WEBGL_multi_draw'];
        return common.filter(function(e){ return list.indexOf(e) >= 0; });
      };
    };
    if (window.WebGLRenderingContext) fix(WebGLRenderingContext.prototype, false);
    if (window.WebGL2RenderingContext) fix(WebGL2RenderingContext.prototype, true);
  });
''';
  }

  static const String _audio = r'''
  safe(function(){
    if (window.AnalyserNode) {
      var P = AnalyserNode.prototype;
      function noiseFloat(a, amt){ for (var i = 0; i < a.length; i++) { a[i] += (rnd() - 0.5) * amt; } }
      function noiseByte(a){ for (var i = 0; i < a.length; i++) { a[i] = Math.max(0, Math.min(255, a[i] + ((rnd() * 3) | 0) - 1)); } }
      if (P.getFloatFrequencyData) { var gf = P.getFloatFrequencyData;
        P.getFloatFrequencyData = function(a){ gf.call(this, a); noiseFloat(a, 0.0002); }; }
      if (P.getFloatTimeDomainData) { var gt = P.getFloatTimeDomainData;
        P.getFloatTimeDomainData = function(a){ gt.call(this, a); noiseFloat(a, 0.0000002); }; }
      if (P.getByteFrequencyData) { var gb = P.getByteFrequencyData;
        P.getByteFrequencyData = function(a){ gb.call(this, a); noiseByte(a); }; }
      if (P.getByteTimeDomainData) { var gbt = P.getByteTimeDomainData;
        P.getByteTimeDomainData = function(a){ gbt.call(this, a); noiseByte(a); }; }
    }
    // Offline rendering is the classic audio fingerprint: a tiny
    // stable offset in the rendered buffer changes the hash without
    // changing anything a person could hear.
    if (window.OfflineAudioContext) {
      var sr = OfflineAudioContext.prototype.startRendering;
      OfflineAudioContext.prototype.startRendering = function(){
        return sr.call(this).then(function(buf){
          try {
            for (var ch = 0; ch < buf.numberOfChannels; ch++) {
              var d = buf.getChannelData(ch);
              for (var i = 0; i < d.length; i += 997) d[i] += (rnd() - 0.5) * 0.0000001;
            }
          } catch (e) {}
          return buf;
        });
      };
    }
  });
''';

  static const String _fonts = r'''
  safe(function(){
    var allow = ['inter','jetbrains mono','arial','helvetica','times new roman','courier new','georgia','verdana','roboto','noto sans','system-ui','sans-serif','serif','monospace','cursive','fantasy'];
    function familyOf(font){
      return String(font).replace(/^.*?\d+(\.\d+)?(px|pt|em|rem|%)\s+/, '').split(',')[0].replace(/['"]/g, '').trim().toLowerCase();
    }
    if (document.fonts && document.fonts.check) {
      var check = document.fonts.check.bind(document.fonts);
      document.fonts.check = function(font, text){
        return allow.indexOf(familyOf(font)) >= 0 ? check(font, text) : false;
      };
    }
    // Width probing: measuring text in a font the phone may not have
    // reveals installed fonts. Non-standard families measure as the
    // generic family, so every phone answers the same.
    function fixMeasure(proto){
      if (!proto || !proto.measureText) return;
      var orig = proto.measureText;
      proto.measureText = function(text){
        try {
          var fam = familyOf(this.font || '');
          if (fam && allow.indexOf(fam) < 0) {
            var saved = this.font;
            this.font = String(saved).replace(/(\d+(\.\d+)?(px|pt|em|rem|%))\s+.*$/, '$1 sans-serif');
            var r = orig.call(this, text);
            this.font = saved;
            return r;
          }
        } catch (e) {}
        return orig.call(this, text);
      };
    }
    if (window.CanvasRenderingContext2D) fixMeasure(CanvasRenderingContext2D.prototype);
    if (window.OffscreenCanvasRenderingContext2D) fixMeasure(OffscreenCanvasRenderingContext2D.prototype);
  });
''';

  String _hardwareScript() {
    final cores = deviceModel ? device.cores : 4;
    final memory = deviceModel ? device.bucketedMemoryGb : 4;
    // Firefox has no deviceMemory at all; adding it would be a tell.
    // Only the Chrome-style identity reports it, bucketed as Chrome does.
    final memoryLine = uaStyle == 'chrome'
        ? "  safe(function(){ Object.defineProperty(navigator, 'deviceMemory', {get: function(){ return $memory; }}); });\n"
        : "  safe(function(){ try { delete Navigator.prototype.deviceMemory; } catch (e) {} });\n";
    return '''
  safe(function(){ Object.defineProperty(navigator, 'hardwareConcurrency', {get: function(){ return $cores; }}); });
$memoryLine''';
  }

  String _deviceScript() {
    final chrome = uaStyle == 'chrome';
    return '''
  safe(function(){
    var model = ${jsonEncode(device.model)};
    var android = ${jsonEncode(device.androidVersion)};
    var chromeStyle = ${chrome ? 'true' : 'false'};
    // Client hints, when the engine offers them, describe the same
    // phone as the rest of the identity.
    if (!chromeStyle) {
      // Firefox has no client hints; absence is the protection.
      try { delete Navigator.prototype.userAgentData; } catch (e) {}
      return;
    }
    var brands = [{brand: 'Chromium', version: '131'}, {brand: 'Google Chrome', version: '131'}, {brand: 'Not_A Brand', version: '24'}];
    var uaData = {
      brands: brands, mobile: true, platform: 'Android',
      getHighEntropyValues: function(hints){
        return Promise.resolve({
          architecture: 'arm', bitness: '64', brands: brands,
          fullVersionList: brands.map(function(b){ return {brand: b.brand, version: b.version + '.0.0.0'}; }),
          mobile: true, model: model,
          platform: 'Android', platformVersion: android + '.0.0',
          uaFullVersion: ${jsonEncode(kIdentityChromeVersion)}
        });
      },
      toJSON: function(){ return {brands: brands, mobile: true, platform: 'Android'}; }
    };
    try { Object.defineProperty(Navigator.prototype, 'userAgentData', {get: function(){ return uaData; }, configurable: true}); } catch (e) {}
  });
''';
  }

  String _screenScript() {
    final w = resolvedScreenWidth;
    final h = resolvedScreenHeight;
    final dpr = resolvedScreenDpr;
    return '''
  safe(function(){
    var W = $w, H = $h, DPR = $dpr;
    // The page layout keeps the real viewport, so sites still fit the
    // phone; only the reported screen size is the chosen one.
    var vals = {width: W, height: H, availWidth: W, availHeight: H,
                colorDepth: 24, pixelDepth: 24};
    Object.keys(vals).forEach(function(k){
      try { Object.defineProperty(Screen.prototype, k, {get: function(){ return vals[k]; }, configurable: true}); } catch (e) {}
    });
    try { Object.defineProperty(window, 'devicePixelRatio', {get: function(){ return DPR; }, configurable: true}); } catch (e) {}
    try { Object.defineProperty(window, 'outerWidth', {get: function(){ return W; }, configurable: true}); } catch (e) {}
    try { Object.defineProperty(window, 'outerHeight', {get: function(){ return H; }, configurable: true}); } catch (e) {}
  });
''';
  }

  String _languageScript() {
    final langs = identityLanguage.languages;
    return '''
  safe(function(){
    var LANG = ${jsonEncode(identityLanguage.code)};
    var LANGS = ${jsonEncode(langs)};
    try { Object.defineProperty(Navigator.prototype, 'language', {get: function(){ return LANG; }, configurable: true}); } catch (e) {}
    try { Object.defineProperty(Navigator.prototype, 'languages', {get: function(){ return LANGS.slice(); }, configurable: true}); } catch (e) {}
    // Dates, numbers and sorting default to the chosen language too,
    // unless the page asks for a specific one itself.
    ['DateTimeFormat','NumberFormat','Collator','PluralRules','RelativeTimeFormat','ListFormat','DisplayNames','Segmenter'].forEach(function(name){
      try {
        var Orig = Intl[name];
        if (!Orig) return;
        function Wrapped(locales, opts){
          return new Orig(locales === undefined ? LANG : locales, opts);
        }
        Wrapped.prototype = Orig.prototype;
        if (Orig.supportedLocalesOf) Wrapped.supportedLocalesOf = Orig.supportedLocalesOf;
        Intl[name] = Wrapped;
      } catch (e) {}
    });
  });
''';
  }

  String _batteryScript() {
    if (uaStyle != 'chrome') {
      // The engine already hides battery level from websites. Adding
      // a fake answer would itself be a tell, so just make sure the
      // method stays absent.
      return r'''
  safe(function(){
    try { delete Navigator.prototype.getBattery; } catch (e) {}
  });
''';
    }
    return r'''
  safe(function(){
    // Chrome-style identity only: a calm, common answer, plugged in
    // and full. The real charge level is a quiet identifier.
    var fake = {
      charging: true, chargingTime: 0, dischargingTime: Infinity, level: 1,
      onchargingchange: null, onchargingtimechange: null,
      ondischargingtimechange: null, onlevelchange: null,
      addEventListener: function(){}, removeEventListener: function(){},
      dispatchEvent: function(){ return true; }
    };
    try { Object.defineProperty(Navigator.prototype, 'getBattery', {value: function(){ return Promise.resolve(fake); }, configurable: true, writable: true}); } catch (e) {}
  });
''';
  }

  String _navigatorScript() {
    final touch = deviceModel ? device.touchPoints : 5;
    return '''
  safe(function(){
    var vals = {
      platform: ${jsonEncode(device.platform)},
      vendor: ${uaStyle == 'chrome' ? "'Google Inc.'" : "''"},
      product: 'Gecko', productSub: '20100101',
      appName: 'Netscape', appCodeName: 'Mozilla',
      appVersion: '5.0 (Android ${device.androidVersion})',
      vendorSub: '',
      maxTouchPoints: $touch, pdfViewerEnabled: true,
      webdriver: false
    };
    Object.keys(vals).forEach(function(k){
      try { Object.defineProperty(Navigator.prototype, k, {get: function(){ return vals[k]; }, configurable: true}); } catch (e) {}
    });
    // Firefox reports a fixed built-in plugin list; faking an empty
    // one would stand out. Only the Chrome-style identity empties it.
    if (${uaStyle == 'chrome' ? 'true' : 'false'}) {
      try { Object.defineProperty(Navigator.prototype, 'plugins', {get: function(){ return []; }, configurable: true}); } catch (e) {}
      try { Object.defineProperty(Navigator.prototype, 'mimeTypes', {get: function(){ return []; }, configurable: true}); } catch (e) {}
    }
    try { Object.defineProperty(Navigator.prototype, 'oscpu', {get: function(){ return ${jsonEncode(device.platform)}; }, configurable: true}); } catch (e) {}
    try { Object.defineProperty(Navigator.prototype, 'buildID', {get: function(){ return '20181001000000'; }, configurable: true}); } catch (e) {}
    ${preset == 'maximum' ? r'''
    // Maximum: hide WebGPU and round the storage quota to a common
    // size class, so neither hints at the real hardware.
    try { delete Navigator.prototype.gpu; } catch (e) {}
    try {
      if (navigator.storage && navigator.storage.estimate) {
        var est = navigator.storage.estimate.bind(navigator.storage);
        navigator.storage.estimate = function(){
          return est().then(function(r){
            return {usage: r.usage || 0, quota: 10737418240};
          });
        };
      }
    } catch (e) {}
    ''' : ''}
  });
''';
  }

  static const String _hideExtensions = r'''
  safe(function(){
    // Sites look for extensions through resource timing entries and
    // leaked globals. Extension addresses are removed from timing
    // lists, so a page cannot count or name what is installed. What
    // an extension draws into the page itself (a button, a blocked
    // ad) can still be noticed by a determined site; no browser can
    // fully hide that, and this does not claim to.
    function isExt(url){
      return /^(moz-extension|chrome-extension|safari-web-extension):/i.test(String(url || ''));
    }
    if (window.performance && performance.getEntriesByType) {
      var gebt = performance.getEntriesByType.bind(performance);
      performance.getEntriesByType = function(type){
        return gebt(type).filter(function(e){ return !isExt(e.name); });
      };
      var ge = performance.getEntries.bind(performance);
      performance.getEntries = function(){
        return ge().filter(function(e){ return !isExt(e.name); });
      };
      if (performance.getEntriesByName) {
        var gebn = performance.getEntriesByName.bind(performance);
        performance.getEntriesByName = function(name, type){
          return isExt(name) ? [] : gebn(name, type);
        };
      }
    }
    if (window.PerformanceObserver) {
      var OrigPO = PerformanceObserver;
      function WrappedPO(cb){
        return new OrigPO(function(list, obs){
          var entries = list.getEntries().filter(function(e){ return !isExt(e.name); });
          cb({getEntries: function(){ return entries; },
              getEntriesByType: function(t){ return entries.filter(function(e){ return e.entryType === t; }); },
              getEntriesByName: function(n){ return entries.filter(function(e){ return e.name === n; }); }}, obs);
        });
      }
      WrappedPO.prototype = OrigPO.prototype;
      WrappedPO.supportedEntryTypes = OrigPO.supportedEntryTypes;
      window.PerformanceObserver = WrappedPO;
    }
    try { delete window.browser; } catch (e) {}
    try { delete window.chrome; } catch (e) {}
  });
''';

  static const String _mediaDevices = r'''
  safe(function(){
    // One generic camera, microphone and speaker, with no labels or
    // device ids. Calls still work; the exact hardware list is hidden.
    if (!navigator.mediaDevices) return;
    var generic = [
      {deviceId: '', groupId: '', kind: 'audioinput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'audioinput',label:''}; }},
      {deviceId: '', groupId: '', kind: 'videoinput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'videoinput',label:''}; }},
      {deviceId: '', groupId: '', kind: 'audiooutput', label: '', toJSON: function(){ return {deviceId:'',groupId:'',kind:'audiooutput',label:''}; }}
    ];
    try { navigator.mediaDevices.enumerateDevices = function(){ return Promise.resolve(generic.slice()); }; } catch (e) {}
  });
''';

  static const String _speechVoices = r'''
  safe(function(){
    if (!window.speechSynthesis) return;
    var generic = [{name: 'Default', lang: 'en-US', 'default': true, localService: true, voiceURI: 'default'}];
    try { speechSynthesis.getVoices = function(){ return generic.slice(); }; } catch (e) {}
  });
''';

  static const String _timezone = r'''
  safe(function(){
    // Every standard route to the local zone is rendered in UTC: Intl defaults, the Date
    // string forms, the locale forms and the local getters/setters. An explicit timeZone
    // option chosen by the page is left alone; only the default (the user's zone) is hidden.
    var OrigDTF = Intl.DateTimeFormat;
    var explicit = (typeof WeakSet !== 'undefined') ? new WeakSet() : null;
    function DTF(locales, opts){
      var o = Object.assign({}, opts || {});
      var isDefault = !o.timeZone;
      if (isDefault) o.timeZone = 'UTC';
      var inst = new OrigDTF(locales, o);
      if (!isDefault && explicit) explicit.add(inst);
      return inst;
    }
    DTF.prototype = OrigDTF.prototype;
    DTF.supportedLocalesOf = OrigDTF.supportedLocalesOf;
    Intl.DateTimeFormat = DTF;
    var ro = OrigDTF.prototype.resolvedOptions;
    OrigDTF.prototype.resolvedOptions = function(){
      var o = ro.call(this);
      if (!explicit || !explicit.has(this)) o.timeZone = 'UTC';
      return o;
    };
    if (window.Temporal && Temporal.Now && Temporal.Now.timeZoneId) {
      Temporal.Now.timeZoneId = function(){ return 'UTC'; };
    }
    var P = Date.prototype;
    P.getTimezoneOffset = function(){ return 0; };
    ['FullYear','Month','Date','Day','Hours','Minutes','Seconds','Milliseconds'].forEach(function(n){
      var utc = P['getUTC' + n];
      if (utc) P['get' + n] = function(){ return utc.apply(this, arguments); };
    });
    ['FullYear','Month','Date','Hours','Minutes','Seconds','Milliseconds'].forEach(function(n){
      var utc = P['setUTC' + n];
      if (utc) P['set' + n] = function(){ return utc.apply(this, arguments); };
    });
    var DAYS = ['Sun','Mon','Tue','Wed','Thu','Fri','Sat'];
    var MONTHS = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    function pad(n){ return (n < 10 ? '0' : '') + n; }
    function datePart(d){
      return DAYS[d.getUTCDay()] + ' ' + MONTHS[d.getUTCMonth()] + ' ' + pad(d.getUTCDate()) + ' ' + d.getUTCFullYear();
    }
    function timePart(d){
      return pad(d.getUTCHours()) + ':' + pad(d.getUTCMinutes()) + ':' + pad(d.getUTCSeconds()) +
             ' GMT+0000 (Coordinated Universal Time)';
    }
    P.toDateString = function(){ return isNaN(this.getTime()) ? 'Invalid Date' : datePart(this); };
    P.toTimeString = function(){ return isNaN(this.getTime()) ? 'Invalid Date' : timePart(this); };
    P.toString = function(){
      return isNaN(this.getTime()) ? 'Invalid Date' : datePart(this) + ' ' + timePart(this);
    };
    function locale(kind){
      return function(locales, opts){
        if (isNaN(this.getTime())) return 'Invalid Date';
        var o = Object.assign({}, opts || {});
        if (!o.timeZone) o.timeZone = 'UTC';
        if (kind === 'date' && !o.year && !o.month && !o.day && !o.weekday && !o.dateStyle) {
          o.year = 'numeric'; o.month = 'numeric'; o.day = 'numeric';
        }
        if (kind === 'time' && !o.hour && !o.minute && !o.second && !o.timeStyle) {
          o.hour = 'numeric'; o.minute = 'numeric'; o.second = 'numeric';
        }
        if (kind === 'both' && !o.year && !o.month && !o.day && !o.weekday && !o.hour &&
            !o.minute && !o.second && !o.dateStyle && !o.timeStyle) {
          o.year = 'numeric'; o.month = 'numeric'; o.day = 'numeric';
          o.hour = 'numeric'; o.minute = 'numeric'; o.second = 'numeric';
        }
        return new OrigDTF(locales, o).format(this);
      };
    }
    P.toLocaleDateString = locale('date');
    P.toLocaleTimeString = locale('time');
    P.toLocaleString = locale('both');
    // Date() called as a function returns the current date as a (local) string.
    var OrigDate = window.Date;
    function OxideDate(){
      if (!new.target) return new OrigDate().toString();
      var args = Array.prototype.slice.call(arguments);
      return Reflect.construct(OrigDate, args, new.target);
    }
    OxideDate.prototype = OrigDate.prototype;
    OxideDate.now = OrigDate.now;
    OxideDate.parse = OrigDate.parse;
    OxideDate.UTC = OrigDate.UTC;
    window.Date = OxideDate;
  });
''';

  static const String _footer = '})();';

  /// Everything injected at document start for one tab: fingerprint protection (if on),
  /// the WebRTC policy (if not Default), and the pull-to-refresh scroll gate (if enabled).
  String documentScriptFor({
    required bool onion,
    required String webrtcPolicy,
    required bool pullToRefresh,
  }) {
    final parts = <String>[];
    if (enabled) {
      parts.add(scriptFor(onion: onion));
    } else if (onion) {
      // Onion tabs spoof timezone even when the master toggle is off.
      parts.add(timezoneOnlyScript());
    }
    final rtc = webRtcScriptFor(webrtcPolicy);
    if (rtc.isNotEmpty) parts.add(rtc);
    if (pullToRefresh) parts.add(scrollGateScript);
    return parts.join('\n');
  }

  /// UTC timezone for every tab while Tor is connected (GeckoView, user decision). Its own guard, so it
  /// still runs when the main script already ran without the timezone setting.
  static String torTimezoneScript() =>
      "(function(){ if (window[${pageGuardJs('tz')}]) return; Object.defineProperty(window, ${pageGuardJs('tz')}, {value: true}); "
      "function safe(f){ try { f(); } catch (e) {} }\n$_timezone\n})();";

  /// Timezone-only payload for onion tabs when the master toggle is off.
  static String timezoneOnlyScript() => '$_header\n$_timezone\n$_footer';

  /// WebRTC policy (Privacy & Security > WebRTC IP Leak Policy).
  /// "Default" leaves WebRTC untouched.
  /// "Disable Non-Proxied UDP" forces relay-only ICE transport (`iceTransportPolicy: 'relay'`).
  /// "Force Proxy Only" additionally strips non-TURN/STUN ICE servers and redacts unauthenticated device IDs.
  static String webRtcScriptFor(String policy) {
    if (policy == 'Default') return '';
    if (policy == 'Force Proxy Only') return _webRtcScript(strictProxy: true);
    return _webRtcScript(strictProxy: false);
  }

  /// Reports to native whether a touch starts inside a scrolled page element. Native uses it
  /// to suppress pull-to-refresh while an inner scroll container is not at its top.
  static String get scrollGateScript =>
      '''
(function(){
  if (window[${pageGuardJs('sg')}]) return;
  Object.defineProperty(window, ${pageGuardJs('sg')}, {value: true});
  function innerScrolled(el){
    while (el && el !== document.documentElement && el !== document.body) {
      if (el.scrollTop > 0) return true;
      el = el.parentElement;
    }
    return false;
  }
  document.addEventListener('touchstart', function(e){
    var t = e.target;
    if (t && t.nodeType !== 1) t = t.parentElement;
    var v = innerScrolled(t);
    try { NativeScroll.setInnerScrolled(!!v); } catch (_) {}
  }, {capture: true, passive: true});
})();
''';

  static String _webRtcScript({required bool strictProxy}) {
    final strictBlock = strictProxy
        ? r'''
    if (Array.isArray(o.iceServers)) {
      o.iceServers = o.iceServers.filter(function(srv){
        if (!srv || !srv.urls) return false;
        var urls = Array.isArray(srv.urls) ? srv.urls : [srv.urls];
        srv.urls = urls.filter(function(u){ return /^turns?:/i.test(String(u)); });
        return srv.urls.length > 0;
      });
    }'''
        : '';
    final deviceRedaction = strictProxy
        ? r'''
  if (navigator.mediaDevices && navigator.mediaDevices.enumerateDevices) {
    navigator.mediaDevices.enumerateDevices = function(){ return Promise.resolve([]); };
  }'''
        : '';
    return '''
(function(){
  if (window[${pageGuardJs('rtc')}]) return;
  Object.defineProperty(window, ${pageGuardJs('rtc')}, {value: true});$deviceRedaction
  var Orig = window.RTCPeerConnection || window.webkitRTCPeerConnection;
  if (!Orig) return;
  function Wrapped(cfg, constraints){
    var o = Object.assign({}, cfg || {});
    o.iceTransportPolicy = 'relay';$strictBlock
    return new Orig(o, constraints);
  }
  Wrapped.prototype = Orig.prototype;
  window.RTCPeerConnection = Wrapped;
  if (window.webkitRTCPeerConnection) window.webkitRTCPeerConnection = Wrapped;
})();
''';
  }
}
