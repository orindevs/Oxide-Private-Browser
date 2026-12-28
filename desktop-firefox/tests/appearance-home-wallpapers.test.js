const fs=require("fs"),path=require("path"),vm=require("vm"),assert=require("assert");
const root=path.join(__dirname,"..");
const src=fs.readFileSync(path.join(root,"build/autoconfig/oxide-native.js"),"utf8");
const ctx={console};vm.createContext(ctx);vm.runInContext(src,ctx);
const C=ctx.OxideCore;let n=0;const ok=(v,m)=>{assert(v,m);n++};
const ids=C.SETTINGS_CATEGORIES.filter(Boolean).map(c=>c[0]);
/* On startup merged under General (2026-12-27): no standalone row. */
ok(ids.slice(0,5).join(",")==="appearance,home,search,autofill,performance","Chrome logical order "+ids);
ok(C.WALLPAPERS.length===9&&C.WALLPAPERS[0][1]==="Ember Hills","9 Android wallpapers");
for(const [id,name,file] of C.WALLPAPERS){
  ok(fs.existsSync(path.join(root,"home/wallpapers",file)),file+" bundled");
  ok(C.wallpaperCss(id).image.includes("wallpapers/"+file),id+" css");
}
ok(C.wallpaperCss("unknown").image.includes("ember_wallpaper"),"fallback ember");
ok(C.appearanceChoice("light",["dark","light"],"dark")==="light","theme choice");
ok(C.appearanceChoice("evil",["dark"],"dark")==="dark","choice fallback");
for(const t of ["Theme","Font size","Density","Tab shape","Sidebar position","Bookmarks bar","wpgrid"])
  ok(src.includes(t),"control "+t);
console.log("appearance-home-wallpapers "+n+"/"+n+" pass");
// General/Languages, Extensions developer mode, Sync QR/NAS, System
const src2 = src;
assert(!C.SETTINGS_CATEGORIES.some(c=>c&&c[0]==="languages"),"no Languages sidebar");
assert(C.settingsCategory("languages")==="general","languages->general");
assert(!src2.includes("Built into Oxide"),"no built-in section");
assert(src2.includes("Install extension from file")&&src2.includes("oxide.extensions.developerMode"),"dev mode");
assert(C.qrSvg("oxide-test").includes("<svg"),"qr svg");
assert(C.qrChunks("x".repeat(200)).length===3,"qr chunks");
assert(src2.includes("Your own home server")&&src2.includes("/oxide-sync/blob"),"nas");
assert(src2.includes("Update type")&&src2.includes("Keep a crash record on this computer"),"system detail");
console.log("general-ext-sync-system pass");
