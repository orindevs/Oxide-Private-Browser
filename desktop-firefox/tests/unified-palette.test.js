const fs=require('fs'),assert=require('assert');
const s=fs.readFileSync(__dirname+'/../build/autoconfig/oxide-native.js','utf8');
let n=0;const t=(name,fn)=>{fn();n++;console.log('ok',name)};
t('one palette roles',()=>{assert(s.includes('--ox-bg:#121214;--ox-surface:#17171A;--ox-raised:#1C1C1F'))});
t('light+obsidian roles',()=>{assert(s.includes(':root.ox-light{--ox-bg:#F4F4F6'));assert(s.includes(':root.ox-obsidian{--ox-bg:#000000'))});
t('header uses base',()=>{assert(/navigator-toolbox,[\s\S]{0,300}background:var\(--ox-bg\)/.test(s))});
t('settings+about sections sidebar surface',()=>{assert(s.includes('#oxide-native-root .about-pc .card'));assert(/\.nav,#oxide-native-root \.card,[\s\S]{0,400}background:var\(--ox-surface\)/.test(s))});
t('tor header excluded',()=>{assert(s.includes(':root:not([oxide-tor-window="true"]) #navigator-toolbox'))});
console.log(n+'/5 pass');
