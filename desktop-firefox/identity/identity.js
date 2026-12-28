// Oxide Identity Shield — slice 7 UI.
// Readout values are read live from this browser (never invented).
// Protection toggles/level/per-site rules persist on-device
// (browser.storage.local in the extension, localStorage in preview);
// engine wiring (prefs/content scripts) is the next slice, so the chip
// says choices are saved rather than claiming protection is applied.
const $ = s => document.querySelector(s);
const ext = (typeof browser !== 'undefined' && browser.storage) ? browser : null;
const esc = s => String(s ?? '').replace(/[&<>"']/g,
  c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const store = {
  get(k, d) { try { return JSON.parse(localStorage.getItem('oxide-identity-' + k)) ?? d; } catch { return d; } },
  set(k, v) {
    try { localStorage.setItem('oxide-identity-' + k, JSON.stringify(v)); } catch { /* preview */ }
    if (ext) ext.storage.local.set({ ['oxideIdentity-' + k]: v }).catch(() => {});
  }
};

const ICONS = {
  canvas: '<rect x="3" y="5" width="18" height="14" rx="2"/><circle cx="9" cy="10" r="1.6"/><path d="m5 17 5-4 3 2 3-3 3 3"/>',
  webgl: '<path d="M12 3 21 8v8l-9 5-9-5V8z"/><path d="M12 12 21 8M12 12v9M12 12 3 8"/>',
  audio: '<path d="M4 10v4h3l5 4V6l-5 4z"/><path d="M16 9a4 4 0 0 1 0 6M18.5 6.5a8 8 0 0 1 0 11"/>',
  fonts: '<path d="M5 20 12 4l7 16M7.5 14h9"/>',
  screen: '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M9 20h6M12 16v4"/>',
  hardware: '<rect x="7" y="7" width="10" height="10" rx="2"/><path d="M10 3v4M14 3v4M10 17v4M14 17v4M3 10h4M3 14h4M17 10h4M17 14h4"/>',
  timezone: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
  battery: '<rect x="3" y="8" width="15" height="8" rx="2"/><path d="M21 11v2M7 11v2M11 11v2"/>',
  letterbox: '<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 5v14M17 5v14"/>'
};
const PROTECTIONS = [
  ['canvas', 'Canvas', 'Adds uniform noise so canvas drawings cannot identify you'],
  ['webgl', 'WebGL renderer', 'Reports a common graphics renderer instead of your exact GPU'],
  ['audio', 'Audio context', 'Slight uniform variation in audio fingerprinting'],
  ['fonts', 'Installed fonts', 'Only common system fonts are visible to sites'],
  ['screen', 'Screen size', 'Rounds window size to common buckets'],
  ['hardware', 'Hardware details', 'Limits CPU cores and memory sites can read'],
  ['timezone', 'Timezone & language', 'Matches your chosen region, not your exact location'],
  ['battery', 'Battery & sensors', 'Battery level and motion sensors stay hidden'],
  ['letterbox', 'Letterboxing', 'Grey margins round the page to a common size so your exact window size cannot identify you (Maximum / Private)']
];

const MIGRATE = { standard:'balanced', strict:'maximum' };
let level = MIGRATE[store.get('level','balanced')] || store.get('level','balanced');
if (!['balanced','maximum','custom','off'].includes(level)) level='balanced';
const CUSTOM_FIELDS = [
 ['profile','Device / PC profile',[['Common Windows laptop','laptop'],['Windows desktop','desktop'],['Windows gaming PC','gaming'],['Windows ultrabook','ultrabook'],['Linux desktop','linux'],['Linux laptop','linuxLaptop'],['Chromebook','chromebook'],['MacBook Air','mac'],['MacBook Pro','macPro'],['iMac','imac']]],
 ['ram','Memory (device memory)',[['2 GB',2],['4 GB',4],['6 GB',6],['8 GB',8],['12 GB',12],['16 GB',16],['24 GB',24],['32 GB',32],['64 GB',64]]],
 ['cpu','CPU cores',[['2 cores',2],['4 cores',4],['6 cores',6],['8 cores',8],['12 cores',12],['16 cores',16],['24 cores',24],['32 cores',32]]],
 ['screen','Screen size',[['1024 × 768','1024x768'],['1280 × 720','1280x720'],['1280 × 800','1280x800'],['1366 × 768','1366x768'],['1440 × 900','1440x900'],['1512 × 982','1512x982'],['1536 × 864','1536x864'],['1600 × 900','1600x900'],['1680 × 1050','1680x1050'],['1728 × 1117','1728x1117'],['1920 × 1080','1920x1080'],['1920 × 1200','1920x1200'],['2560 × 1080','2560x1080'],['2560 × 1440','2560x1440'],['2560 × 1600','2560x1600'],['2880 × 1800','2880x1800'],['3440 × 1440','3440x1440'],['3840 × 2160','3840x2160'],['5120 × 2880','5120x2880']]],
 ['dpr','Pixel ratio',[['1×',1],['1.25×',1.25],['1.5×',1.5],['1.75×',1.75],['2×',2],['2.5×',2.5],['3×',3]]],
 ['gpu','Graphics (WebGL renderer)',[
   ['Intel UHD 620','ANGLE (Intel, Intel(R) UHD Graphics 620 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['Intel UHD (common)','ANGLE (Intel, Intel(R) UHD Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['Intel Iris Xe','ANGLE (Intel, Intel(R) Iris(R) Xe Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['Intel Arc','ANGLE (Intel, Intel(R) Arc(TM) Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['NVIDIA GTX 1650','ANGLE (NVIDIA, NVIDIA GeForce GTX 1650 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['NVIDIA RTX 3050','ANGLE (NVIDIA, NVIDIA GeForce RTX 3050 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['NVIDIA RTX 4060','ANGLE (NVIDIA, NVIDIA GeForce RTX 4060 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['NVIDIA RTX 4070','ANGLE (NVIDIA, NVIDIA GeForce RTX 4070 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['AMD Radeon integrated','ANGLE (AMD, AMD Radeon(TM) Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['AMD RX 6600','ANGLE (AMD, AMD Radeon RX 6600 Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['AMD RX 7800 XT','ANGLE (AMD, AMD Radeon RX 7800 XT Direct3D11 vs_5_0 ps_5_0, D3D11)'],
   ['Apple M1','ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)'],
   ['Apple M2','ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)'],
   ['Apple M3','ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)']]],
 ['timezone','Timezone',[['UTC','UTC'],['Europe/London','Europe/London'],['Europe/Paris','Europe/Paris'],['Europe/Berlin','Europe/Berlin'],['America/New_York','America/New_York'],['America/Chicago','America/Chicago'],['America/Denver','America/Denver'],['America/Los_Angeles','America/Los_Angeles'],['Asia/Dubai','Asia/Dubai'],['Asia/Karachi','Asia/Karachi'],['Asia/Kolkata','Asia/Kolkata'],['Asia/Singapore','Asia/Singapore'],['Asia/Tokyo','Asia/Tokyo'],['Australia/Sydney','Australia/Sydney'],['Pacific/Auckland','Pacific/Auckland']]],
 ['language','Language',[['English (US)','en-US'],['English (UK)','en-GB'],['English (Canada)','en-CA'],['English (Australia)','en-AU'],['Arabic','ar'],['Arabic (UAE)','ar-AE'],['Arabic (Saudi)','ar-SA'],['Urdu','ur'],['Urdu (Pakistan)','ur-PK'],['Hindi','hi'],['Bengali','bn'],['Spanish','es'],['Spanish (Mexico)','es-MX'],['Portuguese (Brazil)','pt-BR'],['French','fr'],['German','de'],['Italian','it'],['Dutch','nl'],['Polish','pl'],['Russian','ru'],['Ukrainian','uk'],['Turkish','tr'],['Persian','fa'],['Chinese (Simplified)','zh-CN'],['Chinese (Traditional)','zh-TW'],['Japanese','ja'],['Korean','ko'],['Indonesian','id'],['Vietnamese','vi']]],
 ['noise','Canvas / audio noise',[['Off','off'],['Low (safer)','low'],['Medium','medium'],['High (stronger)','high']]],
 ['uaStyle','User-agent style',[['Firefox (version only)','firefox'],['Chrome (names the model)','chrome'],['Edge','edge'],['Safari (Mac)','safari']]],
 ['fontSet','Font set',[['Common fonts only','common'],['Windows font set','windows'],['Mac font set','mac'],['Linux font set','linux'],['Minimal (generic only)','minimal']]],
 ['mediaProfile','Camera / microphone profile',[['No camera / microphone','none'],['Laptop camera + microphone','laptop'],['USB webcam + headset','usb'],['Studio camera + microphone','studio']]],
 ['voiceSet','Speech voice set',[['No voices','none'],['English voices','english'],['Multilingual voices','multilingual'],['Windows voice set','windows'],['Mac voice set','mac']]],
 ['batteryLevel','Battery level',[['Hidden','hidden'],['100% · charging','100'],['87% · discharging','87'],['64% · discharging','64'],['42% · discharging','42'],['25% · charging','25']]],
 ['touchPoints','Touch points',[['None (mouse only)',0],['5 (touchscreen)',5],['10 (touchscreen)',10]]],
];
const PROFILES = {
 laptop:{ram:8,cpu:4,screen:'1536x864',dpr:1.25,platform:'Win32',touchPoints:0,fontSet:'windows',mediaProfile:'laptop',voiceSet:'windows',batteryLevel:'87',uaStyle:'firefox',gpu:'ANGLE (Intel, Intel(R) UHD Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)',gpuVendor:'Google Inc. (Intel)'},
 desktop:{ram:16,cpu:8,screen:'2560x1440',dpr:1,platform:'Win32',touchPoints:0,fontSet:'windows',mediaProfile:'usb',voiceSet:'windows',batteryLevel:'hidden',uaStyle:'firefox',gpu:'ANGLE (NVIDIA, NVIDIA GeForce RTX 4060 Direct3D11 vs_5_0 ps_5_0, D3D11)',gpuVendor:'Google Inc. (NVIDIA)'},
 gaming:{ram:32,cpu:16,screen:'2560x1440',dpr:1,platform:'Win32',touchPoints:0,fontSet:'windows',mediaProfile:'studio',voiceSet:'windows',batteryLevel:'hidden',uaStyle:'firefox',gpu:'ANGLE (NVIDIA, NVIDIA GeForce RTX 4070 Direct3D11 vs_5_0 ps_5_0, D3D11)',gpuVendor:'Google Inc. (NVIDIA)'},
 ultrabook:{ram:16,cpu:8,screen:'1920x1200',dpr:1.25,platform:'Win32',touchPoints:10,fontSet:'windows',mediaProfile:'laptop',voiceSet:'windows',batteryLevel:'64',uaStyle:'firefox',gpu:'ANGLE (Intel, Intel(R) Iris(R) Xe Graphics Direct3D11 vs_5_0 ps_5_0, D3D11)',gpuVendor:'Google Inc. (Intel)'},
 linux:{ram:16,cpu:8,screen:'1920x1080',dpr:1,platform:'Linux x86_64',touchPoints:0,fontSet:'linux',mediaProfile:'usb',voiceSet:'english',batteryLevel:'hidden',uaStyle:'firefox',gpu:'Mesa Intel(R) UHD Graphics 620 (KBL GT2)',gpuVendor:'Google Inc. (Intel)'},
 linuxLaptop:{ram:8,cpu:4,screen:'1366x768',dpr:1,platform:'Linux x86_64',touchPoints:0,fontSet:'linux',mediaProfile:'laptop',voiceSet:'english',batteryLevel:'64',uaStyle:'firefox',gpu:'Mesa Intel(R) UHD Graphics 620 (KBL GT2)',gpuVendor:'Google Inc. (Intel)'},
 chromebook:{ram:4,cpu:4,screen:'1366x768',dpr:1,platform:'Linux x86_64',touchPoints:10,fontSet:'common',mediaProfile:'laptop',voiceSet:'english',batteryLevel:'87',uaStyle:'chrome',gpu:'ANGLE (Intel, Intel(R) UHD Graphics 620 Direct3D11 vs_5_0 ps_5_0, D3D11)',gpuVendor:'Google Inc. (Intel)'},
 mac:{ram:16,cpu:8,screen:'1512x982',dpr:2,platform:'MacIntel',touchPoints:0,fontSet:'mac',mediaProfile:'laptop',voiceSet:'mac',batteryLevel:'87',uaStyle:'safari',gpu:'ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)',gpuVendor:'Google Inc. (Apple)'},
 macPro:{ram:32,cpu:12,screen:'1728x1117',dpr:2,platform:'MacIntel',touchPoints:0,fontSet:'mac',mediaProfile:'laptop',voiceSet:'mac',batteryLevel:'64',uaStyle:'safari',gpu:'ANGLE (Apple, ANGLE Metal Renderer: Apple M3, Unspecified Version)',gpuVendor:'Google Inc. (Apple)'},
 imac:{ram:16,cpu:8,screen:'2560x1440',dpr:2,platform:'MacIntel',touchPoints:0,fontSet:'mac',mediaProfile:'usb',voiceSet:'mac',batteryLevel:'hidden',uaStyle:'safari',gpu:'ANGLE (Apple, ANGLE Metal Renderer: Apple M2, Unspecified Version)',gpuVendor:'Google Inc. (Apple)'}
};
let custom = Object.assign({profile:'laptop',ram:8,cpu:4,screen:'1920x1080',dpr:1,
 gpu:CUSTOM_FIELDS.find(f=>f[0]==='gpu')[2][1][1],gpuVendor:'Google Inc. (Intel)',timezone:'UTC',
 language:'en-US',platform:'Win32',noise:'low',uaStyle:'firefox',fontSet:'common',mediaProfile:'none',voiceSet:'none',batteryLevel:'hidden',touchPoints:0}, store.get('custom',{}));
function renderCustom(){
  $('#customGrid').innerHTML = CUSTOM_FIELDS.map(([id,label,opts])=>`
   <label>${label}<select aria-label="${esc(label)}" title="${esc(label)}" data-custom="${id}">${opts.map(([t,v])=>
     `<option value="${esc(v)}" ${String(custom[id])===String(v)?'selected':''}>${esc(t)}</option>`).join('')}</select></label>`).join('');
  document.querySelectorAll('[data-custom]').forEach(sel=>sel.onchange=()=>{
    const id=sel.dataset.custom;
    custom[id]=['ram','cpu','dpr','touchPoints'].includes(id)?Number(sel.value):sel.value;
    if(id==='profile') Object.assign(custom, PROFILES[sel.value]||{});
    if(id==='gpu') custom.gpuVendor = sel.value.includes('NVIDIA')?'Google Inc. (NVIDIA)'
      : sel.value.includes('AMD')?'Google Inc. (AMD)': sel.value.includes('Apple')?'Google Inc. (Apple)':'Google Inc. (Intel)';
    /* Choosing a value turns its surface on, so the dropdown
       actually applies (device/memory/cores/screen included). */
    const SURF={profile:['device','screen','hardware'],ram:['hardware'],cpu:['hardware'],screen:['screen'],dpr:['screen'],gpu:['webgl'],timezone:['timezone'],language:['language'],noise:['canvas','audio'],uaStyle:['device'],fontSet:['fonts'],mediaProfile:['mediaDevices'],voiceSet:['speechVoices'],batteryLevel:['battery'],touchPoints:['navigator','hardware']};
    (SURF[id]||[]).forEach(s=>{toggles[s]=true;});
    store.set('toggles',toggles);
    store.set('custom',custom); if(level!=='custom'){level='custom';store.set('level',level);}
    renderAll();
  });
}
let toggles = store.get('toggles', Object.fromEntries(PROTECTIONS.map(p => [p[0], true])));
let sites = store.get('sites', []);
let seed = store.get('seed', null);
if (!seed) { seed = newSeed(); store.set('seed', seed); }
function newSeed() {
  return [...crypto.getRandomValues(new Uint8Array(16))].map(b => b.toString(16).padStart(2, '0')).join('');
}

function renderProtections() {
  $('#protections').innerHTML = PROTECTIONS.map(([id, name, desc]) => `
    <li><span class="ico"><svg viewBox="0 0 24 24">${ICONS[id]}</svg></span>
      <span class="grow"><b>${name}</b><small>${desc}</small></span>
      <button class="switch" role="switch" data-id="${id}"
        aria-checked="${level==='maximum' || (level!=='off' && toggles[id]!==false && !(level==='balanced'&&['screen','timezone','letterbox'].includes(id)))}" aria-label="${name}"></button></li>`).join('');
  document.querySelectorAll('.switch').forEach(sw => sw.onclick = () => {
    toggles[sw.dataset.id] = sw.getAttribute('aria-checked') !== 'true';
    level = 'custom';
    store.set('toggles', toggles); store.set('level', level); renderAll();
  });
  document.querySelectorAll('#level button').forEach(b => {
    b.classList.toggle('sel', b.dataset.level === level);
    b.onclick = () => {
      level = b.dataset.level;
      if (level === 'maximum') toggles = Object.fromEntries(PROTECTIONS.map(p => [p[0], true]));
      store.set('level', level); store.set('toggles', toggles); renderAll();
    };
  });
  const chip = $('#statusChip');
  chip.classList.toggle('off', level === 'off');
  chip.lastChild.textContent = level === 'off' ? 'Protection off' : level[0].toUpperCase()+level.slice(1)+' preset on';
}

function renderSites() {
  $('#siteList').innerHTML = sites.map((s, i) => `
    <li><span class="grow"><b>${esc(s.host)}</b></span><span class="site-mode">${esc(s.mode)}</span>
    <button class="remove" data-i="${i}" aria-label="Remove ${esc(s.host)}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg></button></li>`).join('');
  $('#siteEmpty').style.display = sites.length ? 'none' : '';
  document.querySelectorAll('.remove').forEach(b => b.onclick = () => {
    sites.splice(+b.dataset.i, 1); store.set('sites', sites); renderSites();
  });
}
$('#addSite').onsubmit = e => {
  e.preventDefault();
  const host = $('#siteInput').value.trim().toLowerCase()
    .replace(/^https?:\/\//, '').replace(/\/.*$/, '');
  if (!/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(host)) {
    $('#siteInput').setAttribute('aria-invalid', 'true');
    window.OxideState?.announce('Enter a site like example.com.', true);
    $('#siteInput').focus(); return;
  }
  $('#siteInput').removeAttribute('aria-invalid');
  sites = sites.filter(s => s.host !== host);
  sites.push({ host, mode: $('#siteMode').value });
  store.set('sites', sites); $('#siteInput').value = ''; renderSites();
};

function webglRenderer() {
  try {
    const gl = document.createElement('canvas').getContext('webgl');
    const ext = gl.getExtension('WEBGL_debug_renderer_info');
    return ext ? gl.getParameter(ext.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER);
  } catch { return 'Not available'; }
}
async function canvasHash() {
  const c = document.createElement('canvas'); c.width = 240; c.height = 60;
  const x = c.getContext('2d');
  x.textBaseline = 'top'; x.font = '16px Arial'; x.fillStyle = '#f60';
  x.fillRect(100, 5, 80, 20); x.fillStyle = '#069';
  x.fillText('Oxide Identity Shield', 2, 15);
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(c.toDataURL()));
  return [...new Uint8Array(buf)].map(b => b.toString(16).padStart(2, '0')).join('').slice(0, 16) + '…';
}
async function readout() {
  const rows = [
    ['Engine version', navigator.userAgent.match(/rv:([\d.]+)/)?.[1] ?? 'Unknown'],
    ['Platform', navigator.platform || 'Unknown'],
    ['Screen', `${screen.width} × ${screen.height} · ${screen.colorDepth}-bit`],
    ['Window', `${innerWidth} × ${innerHeight}`],
    ['Timezone', Intl.DateTimeFormat().resolvedOptions().timeZone],
    ['Language', navigator.language],
    ['CPU cores', navigator.hardwareConcurrency ?? 'Hidden'],
    ['RAM reported', navigator.deviceMemory ? navigator.deviceMemory + ' GB' : 'Hidden'],
    ['Touch points', navigator.maxTouchPoints],
    ['Graphics', webglRenderer()]
  ];
  const PICK={'Engine version':'uaStyle','Platform':'profile','Screen':'screen','Window':'screen','Timezone':'timezone','Language':'language','CPU cores':'cpu','RAM reported':'ram','Touch points':'touchPoints','Graphics':'gpu'};
  $('#readout').innerHTML = rows.map(([k, v]) =>
    `<div${PICK[k]?` data-pick="${PICK[k]}" role="button" tabindex="0" title="Customize ${esc(k)}" style="cursor:pointer"`:''}><dt>${esc(k)}</dt><dd title="${esc(v)}">${esc(v)}</dd></div>`).join('');
  document.querySelectorAll('#readout [data-pick]').forEach(row=>{
    const open=()=>{const sel=document.querySelector(`[data-custom="${row.dataset.pick}"]`);
      if(sel){sel.scrollIntoView({block:'center'});sel.focus();
        try{sel.showPicker&&sel.showPicker();}catch(e){}}};
    row.onclick=open;
    row.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();open();}};
  });
  $('#canvasHash').textContent = await canvasHash();
}
const readoutSafe = () => readout().catch(() =>
  window.OxideState?.announce(
    "Couldn't finish checking what sites can see. Try Re-check.", true));
$('#recheck').onclick = () => OxideState.busy(
  document.querySelector('.readout'), readoutSafe(),
  'Re-checking what sites can see');
$('#burnSeed').onclick = () => { seed = newSeed(); store.set('seed', seed); renderSeed(); };
function renderSeed() { $('#seed').textContent = seed; }
function renderAll() { renderProtections(); renderCustom(); renderSites(); renderSeed(); }
renderAll();
OxideState.busy(document.querySelector('.readout'), readoutSafe(),
  'Checking what sites can see');
if (ext) {
  ext.storage.local.get(['oxideIdentity-level', 'oxideIdentity-toggles',
    'oxideIdentity-sites', 'oxideIdentity-seed', 'oxideIdentity-custom']).then(r => {
    level = MIGRATE[r['oxideIdentity-level']] || r['oxideIdentity-level'] || level;
    if (r['oxideIdentity-toggles']) toggles = { ...toggles, ...r['oxideIdentity-toggles'] };
    if (Array.isArray(r['oxideIdentity-sites'])) sites = r['oxideIdentity-sites'];
    if (r['oxideIdentity-seed']) seed = r['oxideIdentity-seed'];
    if (r['oxideIdentity-custom']) custom = { ...custom, ...r['oxideIdentity-custom'] };
    renderAll();
  }).catch(() => {
    window.OxideState?.announce(
      "Couldn't load your saved Identity Shield choices. " +
      "The switches may not show the current choices.", true);
  });
}

/* Chrome whole-row click: protection row label/description toggles
   its switch (guarded so the switch itself never double-toggles). */
document.addEventListener("click", (e) => {
  if (e.target.closest("button,a,input,select,textarea,label")) return;
  const row = e.target.closest("#protections li"); if (!row) return;
  const sw = row.querySelector(".switch");
  if (sw && !sw.disabled) sw.click();
});
