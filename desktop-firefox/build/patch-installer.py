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
                insert += ("  ; Oxide native hosts: Tor bundle+helper "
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
            insert += ("\n  ; Oxide native hosts: Tor bundle+helper "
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

def main(argv):
    if len(argv) != 2:
        print("usage: patch-installer.py /path/to/esr-source",
              file=sys.stderr)
        return 2
    src = pathlib.Path(argv[1])
    found = 0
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
        elif rel.endswith("nsis/uninstaller.nsi"):
            new = patch_host_macros(new, "uninstaller", win_nsis_dir(src))
        if new != text:
            path.write_text(new, encoding="utf-8")
            print(f"  installer patched: {rel}")
        else:
            print(f"  installer already Oxide: {rel}")
    # Verify, do not assume: installer must File the payload and
    # invoke both host macros, uninstaller must invoke both
    # uninstall macros, and no live survey reference may survive.
    problems = []
    for rel, needles in [
            ("browser/installer/windows/nsis/installer.nsi",
             ["!insertmacro OxideTorInstall",
              "!insertmacro OxideVaultInstall", "oxide-payload"]),
            ("browser/installer/windows/nsis/uninstaller.nsi",
             ["!insertmacro OxideTorUninstall",
              "!insertmacro OxideVaultUninstall"])]:
        path = src / rel
        if not path.is_file():
            problems.append(f"{rel} missing")
            continue
        body = path.read_text(encoding="utf-8", errors="replace")
        for needle in needles:
            if needle not in body:
                problems.append(f"{rel}: {needle} not invoked")
    for rel in CANDIDATES:
        path = src / rel
        if path.is_file():
            for line in path.read_text(
                    encoding="utf-8", errors="replace").splitlines():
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
          "unsigned (SmartScreen: Unknown publisher)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
