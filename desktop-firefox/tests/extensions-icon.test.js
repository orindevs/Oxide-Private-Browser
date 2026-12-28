// Extensions icon: exact Lucide puzzle path, used in sidebar,
// Get extensions button and empty state; buttons space icon+label.
const fs = require("fs");
const assert = require("assert");
const src = fs.readFileSync(__dirname +
  "/../build/autoconfig/oxide-native.js", "utf8");
let n = 0; const ok = (c, m) => { assert(c, m); n++; };

ok(src.includes("M15.39 4.39a1 1 0 0 0 1.68-.474 2.5 2.5 0 1 1 " +
  "3.014 3.015"), "exact Lucide puzzle path present");
ok(!src.includes("M14 7V4a2 2 0 0 0-4 0v3H7"), "old blocky puzzle gone");
ok(src.includes('["extensions", "Extensions", "puzzle"]'),
  "sidebar Extensions uses puzzle");
ok(src.includes('icon("puzzle", 18) + "<span>Get extensions</span>"'),
  "Get extensions button uses puzzle 18px");
ok(src.includes('icon("puzzle", 20)') && src.includes('icon("puzzle", 24)'),
  "page empty-state/card icons use puzzle");
ok(src.includes(".btn{display:inline-flex;align-items:center;" +
  "justify-content:center;gap:8px"), "button icon/label spacing");
ok(src.includes(".btn svg{flex:0 0 auto;display:block}"),
  "button icon crisp, no baseline shift");
console.log("extensions-icon " + n + "/" + n + " pass");
