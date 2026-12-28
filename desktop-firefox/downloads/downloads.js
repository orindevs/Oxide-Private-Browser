"use strict";
/* Audit batch 4 slice A: native mirrors the resolved theme into
   slice storage ({oxideTheme}); applying it as html[data-theme]
   lets Obsidian pitch black differ from Dark (CSS mirror at the
   end of the stylesheet). Live via storage.onChanged. */
(function () {
  const apply = (t) => {
    if (t === "light" || t === "dark" || t === "obsidian")
      document.documentElement.dataset.theme = t;
  };
  try {
    const s = (typeof browser !== "undefined" && browser.storage)
      ? browser.storage : null;
    if (!s) return;
    s.local.get("oxideTheme").then((r) => apply(r && r.oxideTheme))
      .catch(() => {});
    s.onChanged.addListener((c) => {
      if (c.oxideTheme) apply(c.oxideTheme.newValue);
    });
  } catch (e) {}
})();

const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)];
const titles={downloads:"Downloads",pdf:"PDF viewer",extensions:"Extensions",
  userscripts:"Userscripts",media:"Media sniffing"};
function show(name){
  $$(".nav").forEach(b=>b.classList.toggle("active",b.dataset.panel===name));
  $$(".panel").forEach(p=>p.classList.toggle("active",p.id==="panel-"+name));
  $("#page-title").textContent=titles[name];
  $("#filter").style.visibility=name==="downloads"?"visible":"hidden";
}
$$(".nav").forEach(b=>b.addEventListener("click",()=>show(b.dataset.panel)));
$$("[data-goto]").forEach(b=>b.addEventListener("click",()=>show(b.dataset.goto)));

/* Ask-where for Retry comes from native Settings (synced into
   storage by Oxide); this page has no settings of its own. */
let prefs = {};
const extStore = (typeof browser !== "undefined" && browser.storage) ? browser : null;
/* Real downloads when running as an Oxide extension page
   (browser.downloads). In a plain preview there is no API, so the
   honest empty state stays — no sample files are invented. */
const api=(typeof browser!=="undefined"&&browser.downloads)?browser:null;
if(api&&browser.storage)browser.storage.local.get(["oxideAskWhere","oxideDownloadsPrefs"]).then(r=>{
  if(typeof r.oxideAskWhere==="boolean")prefs.askWhere=r.oxideAskWhere;
  const d=r.oxideDownloadsPrefs||{};
  const bits=[d.torFailClosed===false?"Tor downloads allowed":"Tor downloads blocked",
    "Speed: "+(d.segments||6)+" connections",
    d.stripExif?"Photo location removed":"Photo location kept",
    d.virusTotal?"VirusTotal hash check on":"VirusTotal check off"];
  const el=document.querySelector("#dl-prefs");
  if(el)el.textContent="Privacy & speed — "+bits.join(" · ")+". Change in Settings, under Downloads.";
}).catch(err=>{
  const el=document.querySelector("#dl-prefs");
  if(el)el.textContent="Could not load your download privacy & speed settings: "+
    (err&&err.message?err.message:String(err));
});
/* Per-action / load error lines: failures are shown where the user
   acted, never swallowed into a silent catch or a fake empty state. */
const esc=s=>String(s??"").replace(/[&<>"']/g,
  c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const errText=err=>err&&err.message?err.message:String(err);
const actionErrors=new Map(); // download id -> message, survives re-render
let loadError=null;           // downloads.search failure, not "no downloads"
let clearError=null;          // Clear completed failure
function errorLine(){
  let el=$("#dl-error");
  if(!el){
    el=document.createElement("div");
    el.id="dl-error"; el.className="card"; el.setAttribute("role","alert");
    el.style.cssText="padding:14px 18px;margin-bottom:12px;color:#FF7A59";
    const list=$("#list"); list.parentNode.insertBefore(el,list);
  }
  return el;
}
function renderLoadError(){
  const el=errorLine();
  const msg=loadError||clearError;
  el.hidden=!msg;
  if(!msg){el.innerHTML="";return;}
  el.innerHTML=`<span></span>${loadError?' <button class="ghost" id="dl-retry" type="button">Retry</button>':""}`;
  el.querySelector("span").textContent=msg;
  const retry=$("#dl-retry");
  if(retry)retry.addEventListener("click",load);
}
const ICONS={
 pause:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><rect x="14" y="4" width="4" height="16" rx="1"/><rect x="6" y="4" width="4" height="16" rx="1"/></svg>',
 play:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="6 3 20 12 6 21 6 3"/></svg>',
 open:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/></svg>',
 folder:'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/></svg>'};
let items=[];
/* Chrome toast grammar: removing from the list (× / Clear completed)
   is reversible, so it shows a black bottom-left toast with Undo and
   no confirm dialog. The erase only runs when the toast expires;
   Undo cancels it. Closing this page first cancels the removal. */
const pendingErase=new Set(); let pendingTimer=null, pendingLabel="";
let toastTimer=null;
function showUndoToast(message,onUndo){
  document.querySelector(".undo-toast")?.remove(); clearTimeout(toastTimer);
  const toast=document.createElement("div");
  toast.className="undo-toast"; toast.setAttribute("role","status");
  const span=document.createElement("span"); span.textContent=message;
  const undo=document.createElement("button");
  undo.type="button"; undo.textContent="Undo";
  undo.addEventListener("click",()=>{clearTimeout(toastTimer);toast.remove();onUndo();});
  toast.append(span,undo); document.body.appendChild(toast);
  toastTimer=setTimeout(()=>toast.remove(),8000);
}
async function flushPendingErase(){
  const ids=[...pendingErase]; pendingErase.clear(); pendingTimer=null;
  for(const id of ids){
    try{ await api.downloads.erase({id}); }
    catch(err){ actionErrors.set(id,
      `Could not remove this download from the list: ${errText(err)}`); }
  }
  if(ids.length) load();
}
function queueErase(ids,label){
  ids.forEach(id=>pendingErase.add(id)); pendingLabel=label;
  clearTimeout(pendingTimer);
  pendingTimer=setTimeout(flushPendingErase,8000);
  render();
  showUndoToast(label,()=>{
    clearTimeout(pendingTimer); pendingTimer=null; pendingErase.clear();
    render();
  });
}
/* Chrome Downloads anatomy: date groups (Today / Yesterday / full
   date), source URL under the filename, a file deleted from disk
   stays listed struck through, and × removes from this list only. */
function dayLabel(ts){
  const d=new Date(ts||Date.now()),now=new Date();
  const start=x=>new Date(x.getFullYear(),x.getMonth(),x.getDate()).getTime();
  const diff=Math.round((start(now)-start(d))/86400000);
  if(diff===0)return "Today";
  if(diff===1)return "Yesterday";
  return d.toLocaleDateString(undefined,
    {day:"numeric",month:"long",year:"numeric"});
}
const fileIcon='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6"/></svg>';
const fmtBytes=n=>{if(!n&&n!==0)return"";const u=["B","KB","MB","GB"];let i=0;
  while(n>=1024&&i<3){n/=1024;i++;}return n.toFixed(i?1:0)+" "+u[i];};
function render(){
  const keepY=scrollY; // PC-fix27 item 17
  const q=$("#filter").value.trim().toLowerCase();
  const visible=items.filter(d=>!pendingErase.has(d.id));
  const shown=visible.filter(d=>((d.filename||"")+" "+(d.url||"")).toLowerCase().includes(q));
  $("#empty").style.display=(shown.length||loadError)?"none":"block";
  if(!shown.length){
    const h=$("#empty h2"),para=$("#empty p");
    if(q&&visible.length){h.textContent="No downloads match";
      para.textContent="Nothing in your downloads matches your search. Try different words, or clear the search above.";}
    else{h.textContent="No downloads yet";
      para.innerHTML="Files you download will appear here, with pause, resume<br>and show-in-folder controls.";}
  }
  renderLoadError();
  $("#clear").disabled=!visible.some(d=>d.state==="complete");
  let html="",lastDay="";
  for(const d of shown){
    const day=dayLabel(d.startTime||d.endTime);
    if(day!==lastDay){html+=`<div class="group-head">${esc(day)}</div>`;lastDay=day;}
    const name=(d.filename||d.url||"Download").split(/[\\/]/).pop();
    const ext=(name.match(/\.([A-Za-z0-9]{1,8})$/)||[])[1]||"";
    const pct=d.totalBytes>0?Math.round(100*d.bytesReceived/d.totalBytes):null;
    const deleted=d.state==="complete"&&d.exists===false;
    const sub=deleted?fmtBytes(d.fileSize||d.totalBytes):
      d.state==="complete"?fmtBytes(d.fileSize||d.totalBytes)+" · Done":
      d.state==="interrupted"?"Interrupted":
      (pct!==null?pct+"% · ":"")+fmtBytes(d.bytesReceived)+" downloaded";
    const btn=(d.state==="in_progress"&&!d.paused?`<button data-act="pause" data-id="${d.id}">${ICONS.pause}Pause</button>`:
      d.paused?`<button data-act="resume" data-id="${d.id}">${ICONS.play}Resume</button>`:
      d.state==="complete"&&!deleted?`<button data-act="open" data-id="${d.id}">${ICONS.open}Open</button>
        <button class="linklike" data-act="show" data-id="${d.id}">${ICONS.folder}Show in folder</button>`:
      d.state==="interrupted"&&d.url?`<button data-act="retry" data-id="${d.id}">${ICONS.play}Retry</button>`:"")+
      (d.state==="in_progress"?`<button data-act="cancel" data-id="${d.id}">Cancel</button>`:"");
    const actErr=actionErrors.get(d.id);
    const nameHtml=d.state==="complete"&&!deleted
      ?`<button class="dl-name" data-act="open" data-id="${d.id}" title="Open ${esc(name)}">${esc(name)}</button>`
      :`<span class="dl-name${deleted?" deleted":""}">${esc(name)}</span>`;
    html+=`<div class="item card">
      <span class="dl-icon" aria-hidden="true">${fileIcon}${ext?`<small>${esc(ext.toUpperCase())}</small>`:""}</span>
      <div class="meta"><div class="name">${nameHtml}${deleted?' <span class="dl-deleted-label">Deleted</span>':""}</div>
      ${d.url?`<div class="sub dl-source">${esc(d.url)}</div>`:""}
      ${deleted&&d.filename?`<div class="sub dl-source">${esc(d.filename)}</div>`:""}
      <div class="sub">${sub}</div>${actErr?`<div class="sub dl-action-error" role="alert" style="color:#FF7A59">${esc(actErr)}</div>`:""}</div>${btn}
      ${d.state!=="in_progress"?`<button class="dl-remove" data-act="erase" data-id="${d.id}" title="Remove from list — the file stays on this device" aria-label="Remove ${esc(name)} from this list">×</button>`:""}
    </div>`;
  }
  $("#list").innerHTML=html;
  $$("#list button").forEach(b=>b.addEventListener("click",async()=>{
    const id=+b.dataset.id;
    const item=items.find(d=>d.id===id);
    const act=b.dataset.act;
    const verbs={pause:"pause",resume:"resume",open:"open",
      show:"show in its folder",cancel:"cancel",erase:"remove",
      retry:"retry"};
    actionErrors.delete(id);
    try{
      await ({pause:()=>api.downloads.pause(id),resume:()=>api.downloads.resume(id),
        open:()=>api.downloads.open(id),show:()=>api.downloads.show(id),
        cancel:()=>api.downloads.cancel(id),
        erase:()=>{ queueErase([id],
          `“${(item.filename||item.url||"Download").split(/[\\/]/).pop()}” removed from list — the file stays on this device`);
          return Promise.resolve(); },
        retry:()=>{
          const u=new URL(item.url);
          if(!/^https?:$/.test(u.protocol)||
             u.hostname.toLowerCase().endsWith(".onion"))
            throw new Error("That download cannot be retried here.");
          let name=(item.filename||"").split(/[\\/]/).pop()||"";
          if(!name||name==="."||name===".."||
             /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i.test(name))
            name=undefined;
          return api.downloads.download({url:item.url,
            filename:name,saveAs:!!prefs.askWhere});
        }})[act]();
    }catch(err){
      actionErrors.set(id,`Could not ${verbs[act]||act} this download: ${errText(err)}`);
      render();
    }
    setTimeout(load,300);}));
  if(scrollY!==keepY)scrollTo(0,keepY);
}
async function load(){
  if(!api){render();return;}
  try{
    items=await api.downloads.search({orderBy:["-startTime"],limit:100});
    loadError=null;
  }catch(err){
    // Not an empty list: keep whatever was already shown and say so.
    loadError=`Could not load your downloads: ${errText(err)}`;
  }
  render();
}
$("#filter").addEventListener("input",render);
$("#clear").addEventListener("click",()=>{
  if(!api)return;
  const done=items.filter(d=>d.state==="complete"&&!pendingErase.has(d.id));
  if(!done.length)return;
  queueErase(done.map(d=>d.id),
    `${done.length} completed download${done.length===1?"":"s"} cleared from list — the files stay on this device`);
});
if(api&&api.downloads.onChanged)api.downloads.onChanged.addListener(load);
load();

/* Extensions: real list via management API when available. */
