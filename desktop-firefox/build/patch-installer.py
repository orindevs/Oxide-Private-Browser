#!/usr/bin/env python3
"""Patch the ESR Windows installer for Oxide (per-user, no UAC).

Run by apply-branding.sh against the ESR source tree. The stock
Firefox installer is a 7-Zip SFX stub (7zSD.sfx + app.tag) wrapping
an NSIS setup.exe; both layers carried Firefox branding and the
NSIS layer elevated non-admin users (NONADMIN_ELEVATE) to install
per-machine. Oxide ships per-user only:

  * SFX stub Title="Oxide Browser Setup" (app.tag)
  * no NONADMIN_ELEVATE / UAC elevation, RequestExecutionLevel user
  * default install dir %LOCALAPPDATA%\\Programs\\Oxide
  * SetShellVarContext current; registry writes/deletes HKCU
    (reads of HKLM are kept so an old per-machine install is
    still detected)
  * NSIS icon = Oxide branding firefox.ico, obsidian colours come
    from branding.nsi (COMMON_BACKGROUND_COLOR)
  * version keys: Oxide Browser Setup / Orin Developers /
    OriginalFilename (the SFX exe itself is post-processed by
    build/windows/pullback-0.1.0-beta/fixver.py at packaging)

The installer is UNSIGNED: Windows SmartScreen will say
"Unknown publisher". Nothing here fakes a certificate.

Custom UI (2026-12-28, approved concept images 04-07): the stock
MUI wizard pages are replaced with nsDialogs pages from
build/installer-ui/oxide-installer-ui.nsh (staged into the ESR
tree by this script): Step 1 Install (brand panel, desktop/start
-menu toggles on, import off+disabled "asked on first launch",
install path + Change, licence + honest unsigned note), Step 2
the real instfiles page (real progress bar, stage DetailPrint
lines, Cancel kept), Step 3 Done (Launch Oxide, default-browser
via Windows Settings off, pin-to-taskbar disabled/no fake).
Uninstaller mirrors it: Keep my Oxide data (default) vs Delete
everything, no survey. Silent install/uninstall skips the custom
pages (NSIS does that itself) and every choice defaults safely.
Page anchors are matched defensively (MUI_PAGE_*/MUI_UNPAGE_*
macros, falling back to plain Page lines, in installer.nsi /
uninstaller.nsi or a helper .nsh); if no anchor exists anywhere
verification fails loudly rather than shipping the generic
wizard. Shortcut toggles set any upstream shortcut variable found
in the tree AND are enforced by our own post-section, so they
are never decorative.

Idempotent. Files that do not exist are reported, not fatal —
upstream layout shifts between ESRs — but if NONE of the known
installer files exist the script fails loudly.
"""
import os
import pathlib
import re
import sys

TITLE = "Oxide Browser Setup"
COMPANY = "Orin Developers"
VERSION = os.environ.get("OXIDE_DESKTOP_VERSION", "0.1.2")
if not re.fullmatch(r"\d+\.\d+\.\d+", VERSION):
    raise SystemExit("error: OXIDE_DESKTOP_VERSION must be X.Y.Z")
ORIGINAL_FILENAME = f"oxide-desktop-{VERSION}-beta-win64.exe"
INSTALL_DIR = r"$LOCALAPPDATA\Programs\Oxide"

CANDIDATES = [
    "browser/installer/windows/nsis/app.tag",
    "browser/installer/windows/app.tag",
    "browser/installer/windows/nsis/installer.nsi",
    "browser/installer/windows/nsis/defines.nsi.in",
    "browser/installer/windows/nsis/common.nsh",
    "browser/installer/windows/nsis/uninstaller.nsi",
    "browser/installer/windows/nsis/uninstaller_helpers.nsh",
    "browser/installer/windows/nsis/shared.nsh",
    "browser/installer/windows/nsis/installer_helpers.nsh",
    "browser/installer/windows/nsis/stub.nsi",
    "browser/installer/windows/nsis/stub.nsh",
    "other-licenses/7zstub/firefox/app.tag",
]


def patch_app_tag(text):
    if 'Title="' in text:
        text = re.sub(r'Title="[^"]*"', f'Title="{TITLE}"', text)
    else:
        text = text.replace(";!@Install@!UTF-8!",
                            f';!@Install@!UTF-8!\nTitle="{TITLE}"', 1)
        if TITLE not in text:
            text = f'Title="{TITLE}"\n' + text
    return text


def patch_nsis(text):
    # No elevation: per-user install must never prompt UAC.
    text = re.sub(r"(?m)^\s*!define\s+NONADMIN_ELEVATE\b.*$",
                  "; Oxide per-user: NONADMIN_ELEVATE removed (no UAC)",
                  text)
    text = re.sub(r"(?mi)^(\s*RequestExecutionLevel\s+)(admin|highest)\b",
                  r"\g<1>user", text)
    # UAC plugin / runas elevation calls only. Conditional
    # blocks keyed on NONADMIN_ELEVATE stay intact: with the
    # define gone above they are skipped by NSIS itself.
    text = re.sub(r"(?m)^(\s*)(UAC::RunElevated.*|"
                  r".*ShellExecute.*runas.*)$",
                  lambda m: m.group(1) +
                  "; Oxide per-user: elevation removed: " +
                  m.group(2).strip()
                  if "Oxide per-user" not in m.group(2) else m.group(0),
                  text)
    # Per-user shell context + install dir.
    text = text.replace("SetShellVarContext all",
                        "SetShellVarContext current")
    text = re.sub(
        r"\$PROGRAMFILES(?:64|32)?\\(?:\$\{BrandFullNameInternal\}|\$\{BrandFullName\}|"
        r"\$\{BrandShortName\}|Firefox|Mozilla Firefox|Oxide)",
        INSTALL_DIR.replace("\\", "\\\\"), text)
    text = re.sub(r'(!define\s+INSTDIR_REG_KEY\s+)"HKLM"',
                  r'\1"HKCU"', text)
    # Registry writes/deletes go to HKCU; reads stay (detect old
    # per-machine installs). Native-messaging hosts included.
    text = re.sub(r"\b(WriteRegStr|WriteRegDWORD|WriteRegBin|"
                  r"DeleteRegKey|DeleteRegValue)\s+HKLM\b",
                  r"\1 HKCU", text)
    # Per-user: $RegHive must stay HKCU even for admin users, or
    # SetUninstallKeys writes the uninstall entry to HKLM (seen on
    # the 0.1.1 test install as Administrator). The stock
    # InstallerTest write-probe logic then runs its else branch
    # with SHCTX=current, which is the per-user behaviour we want.
    text = text.replace('StrCpy $RegHive "HKLM"',
                        'StrCpy $RegHive "HKCU" ; Oxide per-user')
    # AppVersion (DisplayVersion / VI FileVersion) is the Oxide
    # version, not the ESR engine version.
    text = re.sub(r'(!define\s+AppVersion\s+")[^"]*(")',
                  r"\g<1>" + VERSION + r"\g<2>", text)
    # Version resource keys (NSIS setup.exe layer).
    for key, value in [("FileDescription", TITLE),
                       ("ProductName", TITLE),
                       ("CompanyName", COMPANY),
                       ("OriginalFilename", ORIGINAL_FILENAME),
                       ("InternalName", TITLE),
                       ("LegalCopyright", "© 2026 Orin Developers")]:
        text = re.sub(
            r'(VIAddVersionKey\s+(?:/LANG=\$\{[^}]+\}\s+)?"'
            + key + r'"\s+")[^"]*(")',
            lambda m, v=value: m.group(1) + v + m.group(2), text)
    # NO uninstall survey (defect 21): stock uninstaller opens a
    # Mozilla qsurvey page via ${URLUninstallSurvey}. branding.nsi
    # defines it empty; also comment out every survey call/define
    # in the ESR NSIS tree so no window opens on uninstall, ever.
    text = re.sub(r'(?mi)^(\s*!define\s+URLUninstallSurvey\s+)\"[^\"]+\"',
                  r'\1"" ; Oxide: no uninstall survey', text)
    text = re.sub(
        r"(?mi)^(\s*)(.*(?:UninstallSurvey|qsurvey|survey\.mozilla).*)$",
        # Keep Function/FunctionEnd headers: commenting the header
        # orphans the body and breaks makensis. The (now uncalled)
        # function body only ExecShells the empty define.
        lambda m: m.group(0) if "Oxide: no uninstall survey" in m.group(2)
        or m.group(2).lstrip().startswith(";")
        or m.group(2).lstrip().lower().startswith(("function ", "functionend"))
        else m.group(1) + "; Oxide: no uninstall survey: "
        + m.group(2).strip(), text)
    # Wizard artwork: Oxide bitmaps, never seeded unofficial/Firefox
    # artwork (defect 21).
    text = re.sub(r'(!define\s+MUI_HEADERIMAGE_BITMAP\s+")[^"]*(")',
                  r"\g<1>${MOZ_BRANDING_DIRECTORY}\\wizHeader.bmp\g<2>",
                  text)
    text = re.sub(r'(!define\s+MUI_HEADERIMAGE_BITMAP_RTL\s+")[^"]*(")',
                  r"\g<1>${MOZ_BRANDING_DIRECTORY}\\wizHeaderRTL.bmp\g<2>",
                  text)
    text = re.sub(
        r'(!define\s+MUI_WELCOMEFINISHPAGE_BITMAP\s+")[^"]*(")',
        r"\g<1>${MOZ_BRANDING_DIRECTORY}\\wizWatermark.bmp\g<2>", text)
    text = re.sub(
        r'(!define\s+MUI_UNWELCOMEFINISHPAGE_BITMAP\s+")[^"]*(")',
        r"\g<1>${MOZ_BRANDING_DIRECTORY}\\wizWatermark.bmp\g<2>", text)
    # Uninstall entry publisher/display name: Orin Developers/Oxide,
    # never a hardcoded Mozilla/Firefox (defect 21/25).
    text = re.sub(r'(WriteRegStr\s+HKCU\s+[^\n]*"Publisher"\s+)"[^"]*"',
                  r'\1"' + COMPANY + '"', text)
    text = re.sub(r'(WriteRegStr\s+HKCU\s+[^\n]*"DisplayName"\s+)'
                  r'"(?:Mozilla Firefox|Firefox)"',
                  r'\1"Oxide Browser"', text)
    # Installer icon: Oxide branding icon, never the stock one.
    text = re.sub(r'(!define\s+MUI_ICON\s+")[^"]*(")',
                  r"\g<1>${MOZ_BRANDING_DIRECTORY}\\firefox.ico\g<2>",
                  text)
    text = re.sub(r'(!define\s+MUI_UNICON\s+")[^"]*(")',
                  r"\g<1>${MOZ_BRANDING_DIRECTORY}\\firefox.ico\g<2>",
                  text)
    return text


MACRO_MARKER = "; Oxide native hosts (Tor + Vault, HKCU)"
PAYLOAD_MARKER = "; Oxide payload (stage-package.py)"


def win_nsis_dir(src):
    """Absolute Windows path of the NSIS dir for OXIDE_NSIS_DIR.

    installer.nsi/uninstaller.nsi are copied flat into objdir
    instgen/ and compiled there (makensis.mk), so relative
    oxide-tor/oxide-payload paths do not resolve. Absolute paths
    generated at apply time do. MozillaBuild passes /c/... paths.
    """
    s = str(src).replace("\\", "/")
    if len(s) > 2 and s[0] == "/" and s[2] == "/":
        s = s[1].upper() + ":" + s[2:]
    return (s.rstrip("/") +
            "/browser/installer/windows/nsis").replace("/", "\\")


def patch_host_macros(text, kind, nsis_dir="."):
    """Wire the Tor/Vault native-host NSIS fragments in.

    They existed for a release without ever being invoked, so a
    fresh install had no oxide_tor / oxide_vault_keychain
    registration (Tor + Vault helper dead). Fragments are staged
    by apply-branding.sh beside installer.nsi as oxide-tor/ and
    oxide-vault/. Also wires the Oxide payload (autoconfig/
    native/onboarding, fonts, wallpapers, defaults/pref, profile
    template, distribution policies+XPIs) staged by
    build/stage-package.py into oxide-payload/ in exact
    install-dir layout -- without it the installer ships a stock
    shell (CRIT-01). Idempotent via markers.
    """
    # Migrate trees patched with relative includes (instgen break).
    text = text.replace(
        '!include "oxide-tor\\installer-tor.nsh"',
        '!include "${OXIDE_NSIS_DIR}\\oxide-tor\\installer-tor.nsh"')
    text = text.replace(
        '!include "oxide-vault\\installer-vault.nsh"',
        '!include "${OXIDE_NSIS_DIR}\\oxide-vault\\installer-vault.nsh"')
    text = text.replace('File /r "oxide-payload\\*.*"',
                        'File /r "${OXIDE_NSIS_DIR}\\oxide-payload\\*.*"')
    if MACRO_MARKER in text and "!define OXIDE_NSIS_DIR" not in text:
        text = text.replace(
            MACRO_MARKER + "\n",
            MACRO_MARKER + "\n"
            f'!define OXIDE_NSIS_DIR "{nsis_dir}"\n', 1)
    # Detect by the actual calls, not the marker comment: a tree
    # where the include landed but the section/anchor did not (the
    # original dead-Tor/Vault bug) must be repaired on re-run, not
    # waved through as already patched.
    if kind == "installer":
        have_macros = ("!insertmacro OxideTorInstall" in text
                       and "!insertmacro OxideVaultInstall" in text)
        have_payload = 'oxide-payload\\*.*' in text
    else:
        have_macros = ("!insertmacro OxideTorUninstall" in text
                       and "!insertmacro OxideVaultUninstall" in text)
        have_payload = True
    if MACRO_MARKER not in text:
        text = (MACRO_MARKER + "\n"
                f'!define OXIDE_NSIS_DIR "{nsis_dir}"\n'
                '!include "${OXIDE_NSIS_DIR}\\oxide-tor\\installer-tor.nsh"\n'
                '!include "${OXIDE_NSIS_DIR}\\oxide-vault\\installer-vault.nsh"\n'
                + text)
    if have_macros and (have_payload or kind != "installer"):
        return text
    if kind == "installer":
        # Prefer a dedicated section before -InstallEndCleanup (which
        # records success/telemetry): payload must land before that.
        # WriteUninstaller is not in installer.nsi on ESR 153.9 (it is
        # in uninstaller_helpers.nsh), so anchoring on it appended the
        # section at EOF, after cleanup.
        anchor = re.search(r'(?m)^(Section "-InstallEndCleanup".*)$', text)
        if anchor:
            insert = ('Section "-OxideNativeHosts"\n')
            if not have_payload:
                insert += ("  " + PAYLOAD_MARKER + "\n"
                           '  SetOutPath "$INSTDIR"\n'
                           '  File /r "${OXIDE_NSIS_DIR}\\oxide-payload\\*.*"\n')
            if not have_macros:
                insert += ('  DetailPrint "Setting up Shield & Tor..."\n'
                           "  ; Oxide native hosts: Tor bundle+helper "
                           "and Vault keychain, HKCU registration "
                           "(no UAC).\n"
                           "  !insertmacro OxideTorInstall\n"
                           "  !insertmacro OxideVaultInstall\n")
            insert += "SectionEnd\n\n"
            return text[:anchor.start()] + insert + text[anchor.start():]
        anchor = re.search(r"(?m)^([ \t]*WriteUninstaller\b.*)$", text)
        insert = ""
        if not have_payload:
            insert += ("\n  " + PAYLOAD_MARKER + "\n"
                       '  SetOutPath "$INSTDIR"\n'
                       '  File /r "${OXIDE_NSIS_DIR}\\oxide-payload\\*.*"\n')
        if not have_macros:
            insert += ('\n  DetailPrint "Setting up Shield & Tor..."\n'
                       "  ; Oxide native hosts: Tor bundle+helper "
                       "and Vault keychain, HKCU registration "
                       "(no UAC).\n"
                       "  !insertmacro OxideTorInstall\n"
                       "  !insertmacro OxideVaultInstall\n")
        if anchor:
            text = text[:anchor.end()] + insert + text[anchor.end():]
        else:
            text += ("\nSection \"-OxideNativeHosts\"\n" + insert +
                     "SectionEnd\n")
    elif kind == "uninstaller" and not have_macros:
        anchor = re.search(
            r'(?mi)^([ \t]*Section\s+"Uninstall".*)$', text)
        calls = ("\n  !insertmacro OxideTorUninstall\n"
                 "  !insertmacro OxideVaultUninstall\n")
        if anchor:
            text = text[:anchor.end()] + calls + text[anchor.end():]
        else:
            # No recognisable Uninstall section: a dedicated section
            # still runs on uninstall; silently skipping left Tor/
            # Vault registry entries behind.
            text += ('\nSection "-OxideNativeHostsUninstall"' + calls
                     + "SectionEnd\n")
    return text

UI_MARKER = "; Oxide custom installer UI (nsDialogs)"
UI_FRAGMENT = (pathlib.Path(__file__).resolve().parent
               / "installer-ui" / "oxide-installer-ui.nsh")
# Upstream shortcut variable names seen across Firefox NSIS
# generations. We do not have the ESR tree locally, so whichever
# of these the tree actually declares (Var ...) gets an
# OXIDE_UI_HAS_VAR_<name> define and the fragment sets it from
# the toggles; our apply section enforces the result regardless.
UPSTREAM_SHORTCUT_VARS = [
    "AddDesktopShortcut", "DesktopShortcut",
    "CreateDesktopShortcut", "AddStartMenuShortcut",
    "StartMenuShortcut", "CreateStartMenuShortcut",
]

_PAGE_MUI = re.compile(
    r"^(\s*)!insertmacro\s+MUI_(UN)?PAGE_([A-Z]+)\b(.*)$")
_PAGE_PLAIN = re.compile(
    r"^(\s*)Page\s+(custom|instfiles|directory|components|"
    r"license|welcome|finish)\b(.*)$", re.IGNORECASE)
# Plain "Page custom <fn>" in uninstaller.nsi is an uninstall page
# (fn is un.*); in installer.nsi an un.* fn is too.
_FINISH_NAMES = {"FINISH"}
_INSTFILES_NAMES = {"INSTFILES"}


def _page_anchor(line):
    """Classify a page-declaration line, or None.

    Returns (family, phase): family "install"/"uninstall",
    phase "pre"/"instfiles"/"finish". Our own lines and comments
    never match (idempotency).
    """
    if "OxideUi" in line or line.lstrip().startswith(";"):
        return None
    m = _PAGE_MUI.match(line)
    if m:
        family = "uninstall" if m.group(2) else "install"
        name = m.group(3)
    else:
        m = _PAGE_PLAIN.match(line)
        if not m:
            return None
        name = m.group(2).upper()
        family = "uninstall" if re.search(r"\bun\.", line) \
            else "install"
    if name in _INSTFILES_NAMES:
        phase = "instfiles"
    elif name in _FINISH_NAMES:
        phase = "finish"
    else:
        phase = "pre"
    return family, phase


def _ui_page_lines(family, use_mui_instfiles):
    if family == "install":
        return {
            "pre": "Page custom OxideUiInstallPage "
                   "OxideUiInstallLeave " + UI_MARKER,
            "instfiles": ("!insertmacro MUI_PAGE_INSTFILES"
                          if use_mui_instfiles else "Page instfiles")
                         + " " + UI_MARKER,
            "finish": "Page custom OxideUiDonePage "
                      "OxideUiDoneLeave " + UI_MARKER,
        }
    return {
        "pre": "Page custom un.OxideUiUninstallPage "
               "un.OxideUiUninstallLeave " + UI_MARKER,
        "instfiles": ("!insertmacro MUI_UNPAGE_INSTFILES"
                      if use_mui_instfiles else "Page instfiles")
                     + " " + UI_MARKER,
        "finish": "Page custom un.OxideUiUninstallDonePage "
                  "un.OxideUiUninstallDoneLeave " + UI_MARKER,
    }


def _replace_pages(text, use_mui_instfiles):
    """Swap stock wizard pages for the Oxide nsDialogs pages.

    First pre-instfiles page -> step 1 / uninstall choice, every
    other pre page commented out, instfiles kept in place (real
    progress), finish -> done page. Missing instfiles/finish
    anchors are inserted around the ones that exist. Returns
    (text, families) where families is the set of page families
    that had at least one anchor.
    """
    lines = text.splitlines()
    anchors = {}  # family -> {phase: [line indexes]}
    for i, line in enumerate(lines):
        found = _page_anchor(line)
        if found:
            family, phase = found
            anchors.setdefault(family, {}).setdefault(
                phase, []).append(i)
    if not anchors:
        return text, set()
    out = list(lines)
    inserts = {}  # line index -> [lines to insert before it]
    appends = []
    for family, phases in anchors.items():
        pages = _ui_page_lines(family, use_mui_instfiles)
        pre = phases.get("pre", [])
        inst = phases.get("instfiles", [])
        fin = phases.get("finish", [])
        for j, idx in enumerate(pre):
            indent = re.match(r"\s*", lines[idx]).group(0)
            if j == 0:
                out[idx] = indent + pages["pre"]
            else:
                out[idx] = (indent + "; Oxide custom UI replaces "
                            "stock page: " + lines[idx].strip())
        for j, idx in enumerate(inst):
            indent = re.match(r"\s*", lines[idx]).group(0)
            if j == 0:
                # Keep upstream's own instfiles declaration (its
                # custom-function defines stay wired); just mark.
                if UI_MARKER not in out[idx]:
                    out[idx] = lines[idx].rstrip() + " " + UI_MARKER
            else:
                out[idx] = (indent + "; Oxide custom UI: duplicate "
                            "instfiles page removed: "
                            + lines[idx].strip())
        for j, idx in enumerate(fin):
            indent = re.match(r"\s*", lines[idx]).group(0)
            if j == 0:
                out[idx] = indent + pages["finish"]
            else:
                out[idx] = (indent + "; Oxide custom UI replaces "
                            "stock page: " + lines[idx].strip())
        # Fill gaps so the flow is always step1 -> instfiles ->
        # done. Our own already-wired pages count as present
        # (they are excluded from anchors for idempotency).
        own = {"install": ("OxideUiInstallPage", "OxideUiDonePage"),
               "uninstall": ("un.OxideUiUninstallPage",
                             "un.OxideUiUninstallDonePage")}[family]
        have_pre = bool(pre) or own[0] in text
        have_fin = bool(fin) or own[1] in text
        if not have_pre and inst:
            inserts.setdefault(inst[0], []).append(pages["pre"])
        if not inst:
            anchor = (fin[0] if fin else None)
            if anchor is not None:
                inserts.setdefault(anchor, []).append(
                    pages["instfiles"])
                if not have_pre:
                    inserts[anchor].insert(0, pages["pre"])
            else:
                appends.append(pages["instfiles"])
                if not have_fin:
                    appends.append(pages["finish"])
        elif not have_fin:
            inserts.setdefault(inst[0] + 1, []).append(
                pages["finish"])
    result = []
    for i, line in enumerate(out):
        result.extend(inserts.get(i, []))
        result.append(line)
    result.extend(inserts.get(len(out), []))
    result.extend(appends)
    return "\n".join(result) + ("\n" if text.endswith("\n")
                                 else ""), set(anchors)


def _ui_include_block(kind, nsis_dir, upstream_vars, families):
    defines = []
    if kind == "installer" or "install" in families:
        defines.append("!define OXIDE_UI_INSTALLER")
    if kind == "uninstaller" or "uninstall" in families:
        defines.append("!define OXIDE_UI_UNINSTALLER")
    defines += [f"!define OXIDE_UI_HAS_VAR_{name}"
                for name in upstream_vars]
    return (UI_MARKER + "\n"
            + "\n".join(defines) + "\n"
            + "!ifndef OXIDE_NSIS_DIR\n"
            + f'  !define OXIDE_NSIS_DIR "{nsis_dir}"\n'
            + "!endif\n"
            + '!include "${OXIDE_NSIS_DIR}\\oxide-installer-ui'
              '\\oxide-installer-ui.nsh"\n')


def _ensure_ui_include(text, kind, nsis_dir, upstream_vars,
                       families):
    block = _ui_include_block(kind, nsis_dir, upstream_vars,
                              families)
    # Full-line marker only: page lines carry the marker as a
    # trailing comment and must not count as the include block.
    if not re.search(r"(?m)^" + re.escape(UI_MARKER) + r"$", text):
        # After the Tor/Vault host includes when present (they
        # define OXIDE_NSIS_DIR first); otherwise at the top.
        host = re.search(
            r'(?m)^!include "\$\{OXIDE_NSIS_DIR\}\\oxide-vault'
            r'\\installer-vault\.nsh"\n', text)
        if host:
            return text[:host.end()] + block + text[host.end():]
        return block + text
    # Repair: add any define the block is missing (e.g. an
    # upstream shortcut var appeared in a newer ESR).
    missing = [line for line in block.splitlines()
               if line.startswith("!define OXIDE_UI")
               and line not in text]
    if missing:
        text = text.replace(UI_MARKER + "\n",
                            UI_MARKER + "\n"
                            + "\n".join(missing) + "\n", 1)
    return text


def _ensure_ui_sections(text, kind):
    if kind == "installer":
        if 'Section "-OxideStageChecking"' not in text:
            first = re.search(r"(?m)^Section\s", text)
            section = ('Section "-OxideStageChecking"\n'
                       "  !insertmacro OxideUiStageChecking\n"
                       "SectionEnd\n\n")
            if first:
                text = (text[:first.start()] + section
                        + text[first.start():])
            else:
                text += "\n" + section
        # Stage line for Shield & Tor in the native-hosts section
        # (repair for trees patched before the custom UI).
        if 'DetailPrint "Setting up Shield & Tor..."' not in text \
                and "!insertmacro OxideTorInstall" in text:
            text = text.replace(
                "!insertmacro OxideTorInstall",
                'DetailPrint "Setting up Shield & Tor..."\n'
                "  !insertmacro OxideTorInstall", 1)
        if 'Section "-OxideShortcutChoices"' not in text:
            section = ('Section "-OxideShortcutChoices"\n'
                       "  !insertmacro OxideUiApplyShortcuts\n"
                       "SectionEnd\n\n")
            cleanup = re.search(
                r'(?m)^(Section "-InstallEndCleanup".*)$', text)
            if cleanup:
                # Immediately before cleanup = after upstream
                # sections and after -OxideNativeHosts, so the
                # toggle enforcement sees upstream's shortcuts.
                text = (text[:cleanup.start()] + section
                        + text[cleanup.start():])
            else:
                text += "\n" + section
    elif kind == "uninstaller":
        if 'Section "-OxideDeleteData"' not in text:
            # Appended last: runs after the upstream Uninstall
            # section; body is a no-op unless Delete everything
            # was explicitly picked (never in silent mode).
            text += ('\nSection "-OxideDeleteData"\n'
                     "  !insertmacro OxideUiDeleteData\n"
                     "SectionEnd\n")
    return text


def patch_custom_ui(text, kind, nsis_dir=".", upstream_vars=(),
                    use_mui_instfiles=True, with_sections=True):
    """Wire the nsDialogs pages into one NSIS file.

    Returns (text, families): families that had page anchors.
    Include block + sections are ensured even when this file has
    no page anchors (pages may live in a helper .nsh; the macros
    must still be defined before the sections that use them).
    """
    text, families = _replace_pages(text, use_mui_instfiles)
    # Already-wired pages count as anchored (idempotent re-run).
    if "OxideUiInstallPage" in text or "OxideUiDonePage" in text:
        families.add("install")
    if "un.OxideUiUninstallPage" in text:
        families.add("uninstall")
    text = _ensure_ui_include(text, kind, nsis_dir,
                              upstream_vars, families)
    if with_sections:
        text = _ensure_ui_sections(text, kind)
    return text, families


def scan_upstream_shortcut_vars(src):
    found = []
    for rel in CANDIDATES:
        path = src / rel
        if not path.is_file():
            continue
        body = path.read_text(encoding="utf-8", errors="replace")
        for name in UPSTREAM_SHORTCUT_VARS:
            if name not in found and re.search(
                    r"(?mi)^\s*Var\s+(?:/GLOBAL\s+)?"
                    + name + r"\b", body):
                found.append(name)
    return found


def stage_ui_fragment(src):
    """Copy the nsDialogs fragment into the ESR NSIS tree.

    apply-branding.sh stages Tor/Vault fragments; it is not
    touched for this change, so patch-installer.py stages its
    own fragment the same way. Returns an error string or None.
    """
    if not UI_FRAGMENT.is_file():
        return (f"custom UI fragment missing: {UI_FRAGMENT} "
                "(build/installer-ui/oxide-installer-ui.nsh)")
    dest_dir = (src / "browser/installer/windows/nsis"
                / "oxide-installer-ui")
    dest = dest_dir / "oxide-installer-ui.nsh"
    body = UI_FRAGMENT.read_bytes()
    if not dest.is_file() or dest.read_bytes() != body:
        dest_dir.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(body)
        print("  installer UI fragment staged: "
              "oxide-installer-ui/oxide-installer-ui.nsh")
    return None



def main(argv):
    if len(argv) != 2:
        print("usage: patch-installer.py /path/to/esr-source",
              file=sys.stderr)
        return 2
    src = pathlib.Path(argv[1])
    found = 0
    upstream_vars = scan_upstream_shortcut_vars(src)
    # MUI_PAGE_INSTFILES only exists when MUI2 is included
    # somewhere in the tree; otherwise fall back to Page instfiles.
    use_mui = any(
        (src / rel).is_file() and "MUI2.nsh" in
        (src / rel).read_text(encoding="utf-8", errors="replace")
        for rel in CANDIDATES)
    ui_families = set()
    for rel in CANDIDATES:
        path = src / rel
        if not path.is_file():
            continue
        found += 1
        text = path.read_text(encoding="utf-8", errors="replace")
        new = patch_app_tag(text) if rel.endswith("app.tag") \
            else patch_nsis(text)
        if rel.endswith("nsis/installer.nsi"):
            new = patch_host_macros(new, "installer", win_nsis_dir(src))
            new, fams = patch_custom_ui(
                new, "installer", win_nsis_dir(src),
                upstream_vars, use_mui)
            ui_families |= fams
        elif rel.endswith("nsis/uninstaller.nsi"):
            new = patch_host_macros(new, "uninstaller", win_nsis_dir(src))
            new, fams = patch_custom_ui(
                new, "uninstaller", win_nsis_dir(src),
                upstream_vars, use_mui)
            ui_families |= fams
        if new != text:
            path.write_text(new, encoding="utf-8")
            print(f"  installer patched: {rel}")
        else:
            print(f"  installer already Oxide: {rel}")
    # Page declarations might live in a helper .nsh instead of
    # installer.nsi/uninstaller.nsi (upstream layout shifts).
    # Only go looking there for a family that is still unwired.
    helpers = ["browser/installer/windows/nsis/common.nsh",
               "browser/installer/windows/nsis/installer_helpers.nsh",
               "browser/installer/windows/nsis/uninstaller_helpers.nsh",
               "browser/installer/windows/nsis/shared.nsh"]
    for rel in helpers:
        if {"install", "uninstall"} <= ui_families:
            break
        path = src / rel
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        kind = "uninstaller" if "uninstaller" in rel else "installer"
        new, fams = patch_custom_ui(
            text, kind, win_nsis_dir(src), upstream_vars, use_mui,
            with_sections=False)
        if fams - ui_families:
            ui_families |= fams
            if new != text:
                path.write_text(new, encoding="utf-8")
                print(f"  installer UI pages wired in helper: {rel}")
    stage_error = stage_ui_fragment(src) if found else None
    # Verify, do not assume: installer must File the payload and
    # invoke both host macros, uninstaller must invoke both
    # uninstall macros, and no live survey reference may survive.
    problems = []
    if stage_error:
        problems.append(stage_error)
    for rel, needles in [
            ("browser/installer/windows/nsis/installer.nsi",
             ["!insertmacro OxideTorInstall",
              "!insertmacro OxideVaultInstall", "oxide-payload",
              "oxide-installer-ui\\oxide-installer-ui.nsh",
              'Section "-OxideStageChecking"',
              'Section "-OxideShortcutChoices"',
              "!insertmacro OxideUiApplyShortcuts"]),
            ("browser/installer/windows/nsis/uninstaller.nsi",
             ["!insertmacro OxideTorUninstall",
              "!insertmacro OxideVaultUninstall",
              "oxide-installer-ui\\oxide-installer-ui.nsh",
              'Section "-OxideDeleteData"',
              "!insertmacro OxideUiDeleteData"])]:
        path = src / rel
        if not path.is_file():
            problems.append(f"{rel} missing")
            continue
        body = path.read_text(encoding="utf-8", errors="replace")
        for needle in needles:
            if needle not in body:
                problems.append(f"{rel}: {needle} not invoked")
    # Custom UI must actually be wired: a tree with no page
    # anchors anywhere would silently ship the generic wizard.
    for family, page in [("install", "OxideUiInstallPage"),
                         ("uninstall", "un.OxideUiUninstallPage")]:
        if family not in ui_families:
            problems.append(
                f"custom UI: no {family} page anchors "
                "(MUI_PAGE_*/MUI_UNPAGE_*/Page) found in the ESR "
                f"NSIS tree; {page} not wired -- upstream layout "
                "changed, patch by hand, do not ship the stock "
                "wizard")
    staged = (src / "browser/installer/windows/nsis"
              / "oxide-installer-ui" / "oxide-installer-ui.nsh")
    if found and not staged.is_file():
        problems.append("custom UI fragment not staged into the "
                        "ESR NSIS tree")
    for rel in CANDIDATES:
        path = src / rel
        if path.is_file():
            for line in path.read_text(
                    encoding="utf-8", errors="replace").splitlines():
                # stub.nsi is the separate download stub, not
                # the full installer wizard; leave its pages be.
                if "stub." not in rel and _page_anchor(line) \
                        and _page_anchor(line)[1] != "instfiles":
                    problems.append(
                        f"{rel}: stock wizard page survived: "
                        f"{line.strip()}")
                low = line.lower()
                if ("qsurvey" in low or "uninstallsurvey" in low) \
                        and not line.lstrip().startswith(";") \
                        and not low.lstrip().startswith(
                            ("function ", "functionend")) \
                        and 'urluninstallsurvey ""' not in low:
                    problems.append(f"{rel}: live survey line: "
                                    f"{line.strip()}")
    if problems:
        for prob in problems:
            print(f"error: {prob}", file=sys.stderr)
        return 1
    if not found:
        print("error: no known ESR installer files found under "
              f"{src} — upstream layout changed; patch by hand, "
              "do not ship the stock Firefox installer.",
              file=sys.stderr)
        return 1
    print("  installer: Oxide Browser Setup, per-user "
          r"(%LOCALAPPDATA%\Programs\Oxide), HKCU, no UAC; "
          "custom nsDialogs UI (Install/Installing/Done + "
          "uninstaller keep-data default); "
          "unsigned (SmartScreen: Unknown publisher)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
