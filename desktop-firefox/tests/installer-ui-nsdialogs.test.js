"use strict";
/* Custom nsDialogs installer/uninstaller (2026-12-28, approved
 * concept images 04-07): build/patch-installer.py must replace the
 * stock MUI wizard pages with Oxide nsDialogs pages in a synthetic
 * ESR NSIS tree, stage build/installer-ui/oxide-installer-ui.nsh,
 * keep per-user/HKCU/no-UAC/Tor/Vault/payload/no-survey intact,
 * wire shortcut toggles (upstream vars + enforcement section),
 * default uninstall to keep-data, and be idempotent.
 * No makensis on Linux: NSIS syntax itself is NOT proven here --
 * that proof is owed on the Windows build machine / Qasim's PC.
 * Run: node tests/installer-ui-nsdialogs.test.js */
const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync } = require("child_process");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));
const lacks = (s, ...subs) => subs.every((x) => !s.includes(x));

function fixture(files) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "oxide-esr-"));
  const nsis = path.join(dir, "browser/installer/windows/nsis");
  fs.mkdirSync(nsis, { recursive: true });
  for (const [name, body] of Object.entries(files)) {
    fs.writeFileSync(path.join(nsis, name), body);
  }
  return { dir, nsis };
}
function runPatch(dir) {
  try {
    const out = execFileSync(
      "python3",
      [path.join(root, "build/patch-installer.py"), dir],
      { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
    return { code: 0, out };
  } catch (e) {
    return { code: e.status, out: (e.stdout || "") + (e.stderr || "") };
  }
}

const INSTALLER = `!include "MUI2.nsh"
!include "common.nsh"
!define NONADMIN_ELEVATE
RequestExecutionLevel admin
Name "Firefox"
InstallDir "$PROGRAMFILES64\\Firefox"
Var RegHive
Function .onInit
  StrCpy $RegHive "HKLM"
  SetShellVarContext all
FunctionEnd
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_LICENSE "license.txt"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
Section "Firefox"
  SetOutPath "$INSTDIR"
  WriteRegStr HKLM "Software\\Firefox" "InstallDir" "$INSTDIR"
SectionEnd
Section "-InstallEndCleanup"
  WriteRegStr HKLM "Software\\Firefox" "Done" "1"
SectionEnd
`;
const UNINSTALLER = `!include "MUI2.nsh"
!define URLUninstallSurvey "https://qsurvey.mozilla.com/s3/FirefoxExit"
RequestExecutionLevel admin
!insertmacro MUI_UNPAGE_WELCOME
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_UNPAGE_FINISH
Section "Uninstall"
  DeleteRegKey HKLM "Software\\Firefox"
  ExecShell "open" "\${URLUninstallSurvey}"
SectionEnd
Function un.onInit
FunctionEnd
`;
const COMMON = "Var AddDesktopShortcut\nVar AddStartMenuShortcut\n";

/* ---- main fixture: MUI wizard -> nsDialogs, twice (idempotent) */
{
  const { dir, nsis } = fixture({
    "installer.nsi": INSTALLER,
    "uninstaller.nsi": UNINSTALLER,
    "common.nsh": COMMON,
  });
  const first = runPatch(dir);
  check("patch succeeds on MUI fixture", first.code === 0, first.out);
  const inst1 = fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8");
  const un1 = fs.readFileSync(path.join(nsis, "uninstaller.nsi"), "utf8");
  const second = runPatch(dir);
  check("patch succeeds on re-run", second.code === 0, second.out);
  const inst2 = fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8");
  const un2 = fs.readFileSync(path.join(nsis, "uninstaller.nsi"), "utf8");
  check("idempotent installer.nsi", inst1 === inst2);
  check("idempotent uninstaller.nsi", un1 === un2);

  check("step1 custom page replaces welcome",
    has(inst1, "Page custom OxideUiInstallPage OxideUiInstallLeave"));
  check("done custom page replaces finish",
    has(inst1, "Page custom OxideUiDonePage OxideUiDoneLeave"));
  check("real instfiles page kept between them",
    inst1.indexOf("OxideUiInstallPage") <
      inst1.indexOf("MUI_PAGE_INSTFILES") &&
    inst1.indexOf("MUI_PAGE_INSTFILES") <
      inst1.indexOf("OxideUiDonePage"));
  check("no live stock wizard pages",
    !/^!insertmacro MUI_PAGE_(WELCOME|LICENSE|DIRECTORY|FINISH)/m
      .test(inst1) &&
    !/^!insertmacro MUI_UNPAGE_(WELCOME|CONFIRM|FINISH)/m.test(un1));
  check("uninstaller choice + done pages",
    has(un1, "Page custom un.OxideUiUninstallPage",
        "Page custom un.OxideUiUninstallDonePage",
        "MUI_UNPAGE_INSTFILES"));
  check("fragment staged into ESR tree",
    fs.existsSync(path.join(
      nsis, "oxide-installer-ui/oxide-installer-ui.nsh")) &&
    has(inst1, "oxide-installer-ui\\oxide-installer-ui.nsh",
        "!define OXIDE_UI_INSTALLER") &&
    has(un1, "!define OXIDE_UI_UNINSTALLER"));
  check("upstream shortcut vars detected + defined",
    has(inst1, "!define OXIDE_UI_HAS_VAR_AddDesktopShortcut",
        "!define OXIDE_UI_HAS_VAR_AddStartMenuShortcut"));
  check("stage + shortcut sections wired in order",
    has(inst1, 'Section "-OxideStageChecking"',
        'DetailPrint "Setting up Shield & Tor..."',
        'Section "-OxideShortcutChoices"',
        "!insertmacro OxideUiApplyShortcuts") &&
    inst1.indexOf('Section "-OxideNativeHosts"') <
      inst1.indexOf('Section "-OxideShortcutChoices"') &&
    inst1.indexOf('Section "-OxideShortcutChoices"') <
      inst1.indexOf('Section "-InstallEndCleanup"'));
  check("delete-data section in uninstaller",
    has(un1, 'Section "-OxideDeleteData"',
        "!insertmacro OxideUiDeleteData") &&
    un1.indexOf('Section "Uninstall"') <
      un1.indexOf('Section "-OxideDeleteData"'));
  check("per-user/HKCU/no-UAC intact",
    has(inst1, "RequestExecutionLevel user",
        "$LOCALAPPDATA\\Programs\\Oxide",
        'StrCpy $RegHive "HKCU"',
        "SetShellVarContext current") &&
    lacks(inst1, "NONADMIN_ELEVATE\n", "WriteRegStr HKLM"));
  check("Tor/Vault/payload intact",
    has(inst1, "!insertmacro OxideTorInstall",
        "!insertmacro OxideVaultInstall", "oxide-payload") &&
    has(un1, "!insertmacro OxideTorUninstall",
        "!insertmacro OxideVaultUninstall"));
  check("no live survey",
    !un1.split("\n").some((l) =>
      /qsurvey|UninstallSurvey/.test(l) &&
      !l.trim().startsWith(";") &&
      !l.includes('URLUninstallSurvey ""')));
  fs.rmSync(dir, { recursive: true, force: true });
}

/* ---- fallback fixture: plain Page lines, no MUI2, no finish */
{
  const { dir, nsis } = fixture({
    "installer.nsi": `Name "Firefox"
Page custom preWelcomePage
Page directory
Page instfiles
Section "Firefox"
SectionEnd
Section "-InstallEndCleanup"
SectionEnd
`,
    "uninstaller.nsi": `Page custom un.ConfirmPage
Page instfiles
Section "Uninstall"
SectionEnd
`,
  });
  const r = runPatch(dir);
  check("patch succeeds on plain-Page fixture", r.code === 0, r.out);
  const inst = fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8");
  const un = fs.readFileSync(path.join(nsis, "uninstaller.nsi"), "utf8");
  check("plain pages replaced, done page inserted",
    has(inst, "Page custom OxideUiInstallPage",
        "Page instfiles", "Page custom OxideUiDonePage") &&
    !/^Page (custom preWelcomePage|directory)$/m.test(inst));
  check("plain uninstall pages replaced",
    has(un, "Page custom un.OxideUiUninstallPage",
        "Page custom un.OxideUiUninstallDonePage"));
  const r2 = runPatch(dir);
  check("plain-Page fixture idempotent", r2.code === 0 &&
    fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8") === inst,
    r2.out);
  fs.rmSync(dir, { recursive: true, force: true });
}

/* ---- no anchors anywhere: fail loudly, never ship stock wizard */
{
  const { dir } = fixture({
    "installer.nsi": 'Name "Firefox"\nSection "Firefox"\nSectionEnd\n',
    "uninstaller.nsi": 'Section "Uninstall"\nSectionEnd\n',
  });
  const r = runPatch(dir);
  check("no page anchors fails loudly",
    r.code !== 0 && r.out.includes("no install page anchors"), r.out);
  fs.rmSync(dir, { recursive: true, force: true });
}

/* ---- pages in a helper .nsh + instfiles-only + unpages in
 * ---- installer.nsi (defensive anchors) */
{
  const { dir, nsis } = fixture({
    "installer.nsi": '!include "MUI2.nsh"\n!include "installer_helpers.nsh"\n' +
      'Section "Firefox"\nSectionEnd\nSection "-InstallEndCleanup"\nSectionEnd\n',
    "installer_helpers.nsh":
      "!insertmacro MUI_PAGE_WELCOME\n!insertmacro MUI_PAGE_INSTFILES\n" +
      "!insertmacro MUI_PAGE_FINISH\n",
    "uninstaller.nsi": '!include "MUI2.nsh"\n!insertmacro MUI_UNPAGE_INSTFILES\n' +
      'Section "Uninstall"\nSectionEnd\n',
  });
  const r = runPatch(dir);
  check("helper-pages fixture succeeds", r.code === 0, r.out);
  const helper = fs.readFileSync(
    path.join(nsis, "installer_helpers.nsh"), "utf8");
  const un = fs.readFileSync(path.join(nsis, "uninstaller.nsi"), "utf8");
  check("pages wired in helper, choice/done inserted around instfiles",
    has(helper, "Page custom OxideUiInstallPage",
        "Page custom OxideUiDonePage") &&
    has(un, "Page custom un.OxideUiUninstallPage",
        "MUI_UNPAGE_INSTFILES",
        "Page custom un.OxideUiUninstallDonePage"));
  const r2 = runPatch(dir);
  check("helper-pages fixture idempotent", r2.code === 0 &&
    fs.readFileSync(path.join(nsis, "installer_helpers.nsh"), "utf8")
      === helper, r2.out);
  fs.rmSync(dir, { recursive: true, force: true });
}
{
  const { dir, nsis } = fixture({
    "installer.nsi": '!include "MUI2.nsh"\n!insertmacro MUI_PAGE_WELCOME\n' +
      "!insertmacro MUI_PAGE_INSTFILES\n!insertmacro MUI_UNPAGE_CONFIRM\n" +
      "!insertmacro MUI_UNPAGE_INSTFILES\n" +
      'Section "Firefox"\nSectionEnd\nSection "-InstallEndCleanup"\nSectionEnd\n',
    "uninstaller.nsi": '!include "MUI2.nsh"\n!insertmacro MUI_UNPAGE_CONFIRM\n' +
      "!insertmacro MUI_UNPAGE_INSTFILES\n" +
      'Section "Uninstall"\nSectionEnd\n',
  });
  const r = runPatch(dir);
  const inst = fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8");
  check("unpages inside installer.nsi also replaced",
    r.code === 0 && has(inst, "Page custom un.OxideUiUninstallPage",
      "!define OXIDE_UI_UNINSTALLER"), r.out);
  fs.rmSync(dir, { recursive: true, force: true });
}

/* ---- fragment content: concept mapping + honest defaults */
{
  const frag = read("build/installer-ui/oxide-installer-ui.nsh");
  check("step1 toggles: desktop/start on, import off+disabled",
    has(frag, '"Desktop shortcut"', '"Start menu"',
        '"Import from another browser"',
        "asked on first launch", '"Change"',
        "MIT No Claude License", "Unknown publisher",
        "No admin password, installs only for you"));
  check("done: launch, default via Settings off, pin not faked",
    has(frag, '"Launch Oxide"', '"Make Oxide my default browser"',
        "ms-settings:defaultapps", '"Pin to taskbar"',
        "Right-click Oxide in the Start menu"));
  check("uninstall: keep default, delete explicit, no survey",
    has(frag, '"Keep my Oxide data"', '"Delete everything"',
        "cannot be undone", "No survey, no web page opens") &&
    lacks(frag, "qsurvey", "survey.mozilla"));
  check("silent-safe defaults (empty var = concept default)",
    has(frag, '${If} $OxideDesktopShortcut == "0"',
        '${If} $OxideDeleteData == "1"',
        '${If} $OxideMakeDefault == "1"'));
  check("shortcut enforcement creates + deletes for real",
    has(frag, 'CreateShortCut "$DESKTOP\\Oxide.lnk"',
        'Delete "$DESKTOP\\Oxide.lnk"',
        "Oxide Private Browsing.lnk", "-private-window",
        "SetShellVarContext current"));
  check("delete-everything only Oxide data, never Mozilla profile",
    has(frag, 'RMDir /r "$APPDATA\\Orin\\Oxide"',
        'RMDir /r "$LOCALAPPDATA\\Oxide"') &&
    lacks(frag, 'RMDir /r "$APPDATA\\Mozilla'));
  check("stage lines for instfiles details",
    has(frag, "Checking this computer", "Copying browser files",
        "Shortcuts & default-browser registration"));
  check("brand panel + segments + token colours",
    has(frag, "wizWatermark.bmp", "OxideUiSegments",
        "0x121214", "0x002B6BFF"));
  check("no elevation / HKLM writes in fragment",
    lacks(frag, "RequestExecutionLevel admin", "WriteRegStr HKLM",
          "DeleteRegKey HKLM", "runas"));
}

console.log(`\n${pass} pass, ${fail} fail`);
process.exit(fail ? 1 : 0);
