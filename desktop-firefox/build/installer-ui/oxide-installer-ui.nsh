; Oxide custom installer / uninstaller UI (nsDialogs) -- 2026-12-28.
; Approved concept: oxide-splash-installer-design-2026-12-28 images
; 04-07, PROPOSAL.md section 2 option 1 (nsDialogs pages inside the
; existing upstream ESR NSIS script; no new dependency).
;
; Staged by build/patch-installer.py into the ESR tree at
; browser/installer/windows/nsis/oxide-installer-ui/ and included
; from installer.nsi (OXIDE_UI_INSTALLER) / uninstaller.nsi
; (OXIDE_UI_UNINSTALLER). patch-installer.py replaces the stock
; MUI wizard page macros with Page custom lines pointing at the
; functions below; the instfiles page (real NSIS progress bar +
; details) stays between step 1 and the done page.
;
; Honest limits (see REPORT in the impl folder):
;  * The window frame/titlebar/buttons row stay native Windows and
;    the MUI page area is smaller than the 880x600 concept; layout
;    below is dialog units + percents inside that area, brand panel
;    left / content right like the concept. DPI proof owed on a
;    real Windows PC at 100/125/150%.
;  * Buttons/checkboxes are native Win32 controls recoloured
;    obsidian/ember; no rounded skinning, no animation.
;  * Segoe UI (always on Windows), not GoogleSansFlex: the font is
;    not bundled/registered by this fragment.
;  * Step 2 is the real instfiles page: real progress bar driven
;    by NSIS file copying, stage lines via DetailPrint from our
;    sections. NSIS gives no honest percentage text, so none is
;    shown (the concept's 58% is not faked).
;  * Import + Pin-to-taskbar rows are DISABLED, not fake toggles:
;    import is asked on first launch (onboarding owns it) and
;    Windows 10/11 block programmatic taskbar pinning.
;  * Silent install/uninstall: NSIS skips custom pages itself.
;    Every choice variable treats "" (page never shown) as the
;    concept default -- desktop/start-menu ON, import/default/
;    pin OFF, uninstall KEEP DATA -- so /S needs no .onInit hook
;    (upstream owns .onInit; we never redefine it).
;  * Per-user only: SetShellVarContext current + HKCU everywhere,
;    matching patch-installer.py. No UAC, no survey, no web page.

!ifndef OXIDE_INSTALLER_UI_NSH
!define OXIDE_INSTALLER_UI_NSH

!include "nsDialogs.nsh"
!include "LogicLib.nsh"
!include "WinMessages.nsh"

!ifndef OXIDE_NSIS_DIR
  !define OXIDE_NSIS_DIR "."
!endif
; Real, smooth instfiles progress (guarded: upstream may set it).
!ifndef MUI_INSTFILESPAGE_PROGRESSBAR
  !define MUI_INSTFILESPAGE_PROGRESSBAR "smooth"
!endif

; Token colours. SetCtlColors takes COLORREF (0x00BBGGRR), so ember
; #FF6B2B is 0x002B6BFF; the obsidian/surface greys are symmetric.
!define OXIDE_UI_BG     0x121214
!define OXIDE_UI_PANEL  0x17171A
!define OXIDE_UI_TEXT   0xFFFFFF
!define OXIDE_UI_MUTED  0xADA8A8
!define OXIDE_UI_EMBER  0x002B6BFF
!define OXIDE_UI_TRACK  0x2A2A2E

; Choice state. "" = page not shown (silent) = concept default.
Var OxideDesktopShortcut    ; "0" off, anything else on (default on)
Var OxideStartMenuShortcut  ; "0" off, anything else on (default on)
Var OxideMakeDefault        ; "1" open Windows Settings (default off)
Var OxideLaunchOnFinish     ; "1" launch from done page
Var OxideDeleteData         ; "1" delete profile/vault/Tor (default keep)
Var OxideInstallComplete    ; "1" set by the shortcut-apply section
Var OxideUiDialog
Var OxideUiImage
Var OxideUiFontTitle
Var OxideUiFontHead
Var OxideUiFontBody
Var OxideUiFontSmall
Var OxideUiCtlA
Var OxideUiCtlB
Var OxideUiCtlC
Var OxideUiPathLabel

; ------------------------------------------------------------------
; Shared building blocks (macros: expand in installer AND un. code)
; ------------------------------------------------------------------

; Fonts + hide the MUI button row (our pages carry their own
; Install/Cancel/Launch/Close buttons like the concept). The leave
; functions restore the row so instfiles keeps its real Cancel.
!macro OxideUiBeginPage
  CreateFont $OxideUiFontTitle "Segoe UI" 16 700
  CreateFont $OxideUiFontHead "Segoe UI" 13 700
  CreateFont $OxideUiFontBody "Segoe UI" 9 400
  CreateFont $OxideUiFontSmall "Segoe UI" 8 400
  nsDialogs::Create 1018
  Pop $OxideUiDialog
  ${If} $OxideUiDialog == error
    Abort
  ${EndIf}
  SetCtlColors $OxideUiDialog ${OXIDE_UI_TEXT} ${OXIDE_UI_BG}
  GetDlgItem $0 $HWNDPARENT 1
  ShowWindow $0 ${SW_HIDE}
  GetDlgItem $0 $HWNDPARENT 2
  ShowWindow $0 ${SW_HIDE}
  GetDlgItem $0 $HWNDPARENT 3
  ShowWindow $0 ${SW_HIDE}
  ; Header text if this MUI UI has the standard header controls
  ; (1037 title / 1038 subtitle); harmless no-op otherwise.
  GetDlgItem $0 $HWNDPARENT 1037
  ${If} $0 != 0
    SendMessage $0 ${WM_SETTEXT} 0 "STR:Oxide Browser Setup"
    SetCtlColors $0 ${OXIDE_UI_TEXT} ${OXIDE_UI_BG}
  ${EndIf}
  GetDlgItem $0 $HWNDPARENT 1038
  ${If} $0 != 0
    SendMessage $0 ${WM_SETTEXT} 0 "STR:Private by design. No account, no AI, no telemetry."
    SetCtlColors $0 ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  ${EndIf}
!macroend

!macro OxideUiRestoreButtons
  GetDlgItem $0 $HWNDPARENT 1
  ShowWindow $0 ${SW_SHOW}
  GetDlgItem $0 $HWNDPARENT 2
  ShowWindow $0 ${SW_SHOW}
  GetDlgItem $0 $HWNDPARENT 3
  ShowWindow $0 ${SW_SHOW}
!macroend

; Left brand panel: the existing Oxide wizWatermark.bmp (two-arc
; logo on obsidian, ember strip at the bottom, 164x314) as the
; panel background, headline/tagline/version overlaid. Without the
; branding define, a plain surface-coloured panel + text logo.
; Args: headline, tagline.
!macro OxideUiBrandPanel HEADLINE TAGLINE
  !ifdef MOZ_BRANDING_DIRECTORY
    ${NSD_CreateBitmap} 0 0 34% 100% ""
    Pop $OxideUiCtlA
    ${NSD_SetImage} $OxideUiCtlA "${MOZ_BRANDING_DIRECTORY}\wizWatermark.bmp" $OxideUiImage
  !else
    ${NSD_CreateLabel} 0 0 34% 100% ""
    Pop $OxideUiCtlA
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_TEXT} ${OXIDE_UI_PANEL}
    ${NSD_CreateLabel} 6% 6% 26% 16u "Oxide"
    Pop $OxideUiCtlA
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_EMBER} transparent
    SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontTitle 1
  !endif
  ${NSD_CreateLabel} 5% 34% 27% 34u "${HEADLINE}"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_TEXT} transparent
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontTitle 1
  ${NSD_CreateLabel} 5% 52% 27% 36u "${TAGLINE}"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} transparent
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
  ${NSD_CreateLabel} 5% 86% 27% 12u "Beta - Windows 64-bit"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_EMBER} transparent
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
  ${NSD_CreateLabel} 5% 92% 27% 12u "Orin Developers"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} transparent
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
!macroend

; 3-segment step indicator (ember = reached, track = pending).
; Arg: how many segments are lit (1, 2 or 3).
!macro OxideUiSegments LIT
  ${NSD_CreateLabel} 38% 2% 18% 3u ""
  Pop $OxideUiCtlA
  !if ${LIT} >= 1
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_EMBER} ${OXIDE_UI_EMBER}
  !else
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_TRACK} ${OXIDE_UI_TRACK}
  !endif
  ${NSD_CreateLabel} 58% 2% 18% 3u ""
  Pop $OxideUiCtlA
  !if ${LIT} >= 2
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_EMBER} ${OXIDE_UI_EMBER}
  !else
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_TRACK} ${OXIDE_UI_TRACK}
  !endif
  ${NSD_CreateLabel} 78% 2% 18% 3u ""
  Pop $OxideUiCtlA
  !if ${LIT} >= 3
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_EMBER} ${OXIDE_UI_EMBER}
  !else
    SetCtlColors $OxideUiCtlA ${OXIDE_UI_TRACK} ${OXIDE_UI_TRACK}
  !endif
!macroend

; Right-side heading + plain-language subline.
!macro OxideUiHeading HEADING SUBLINE
  ${NSD_CreateLabel} 38% 7% 58% 16u "${HEADING}"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_TEXT} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontHead 1
  ${NSD_CreateLabel} 38% 15% 58% 22u "${SUBLINE}"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
!macroend

; One toggle row: checkbox (title) + muted description under it.
; Args: top %, title, description, checked (1/0), enabled (1/0).
; Checkbox HWND is left in $OxideUiCtlB for the caller to keep.
!macro OxideUiToggleRow TOP TITLE DESC CHECKED ENABLED
  ${NSD_CreateCheckbox} 38% ${TOP} 58% 12u "${TITLE}"
  Pop $OxideUiCtlB
  SetCtlColors $OxideUiCtlB ${OXIDE_UI_TEXT} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlB ${WM_SETFONT} $OxideUiFontBody 1
  !if ${CHECKED} == 1
    ${NSD_SetState} $OxideUiCtlB ${BST_CHECKED}
  !endif
  !if ${ENABLED} == 0
    EnableWindow $OxideUiCtlB 0
  !endif
  ; description is a separate label under the row (OxideUiToggleDesc)
!macroend

; Description label under a toggle row (top % given by caller).
!macro OxideUiToggleDesc TOP DESC
  ${NSD_CreateLabel} 41% ${TOP} 55% 12u "${DESC}"
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
!macroend

; Primary (ember text on surface; native button face) + quiet
; button. Args: primary text, primary handler, quiet text, quiet
; handler. Handlers are function names in the including script.
!macro OxideUiButtons PRIMARY PRIMARYFN QUIET QUIETFN
  ${NSD_CreateButton} 38% 80% 26% 18u "${PRIMARY}"
  Pop $OxideUiCtlA
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
  ${NSD_OnClick} $OxideUiCtlA ${PRIMARYFN}
  ${NSD_CreateButton} 66% 80% 20% 18u "${QUIET}"
  Pop $OxideUiCtlA
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
  ${NSD_OnClick} $OxideUiCtlA ${QUIETFN}
!macroend

; Advance to the next page (clicks the hidden MUI Next button so
; the page leave function still runs and can Abort).
!macro OxideUiAdvance
  GetDlgItem $0 $HWNDPARENT 1
  SendMessage $0 ${BM_CLICK} 0 0
!macroend

; ------------------------------------------------------------------
; Upstream shortcut variables (defensive wiring).
; patch-installer.py scans the ESR NSIS tree for Var declarations
; with known shortcut names and emits OXIDE_UI_HAS_VAR_<name>
; defines before including this file. When upstream has such a
; variable we set it from our toggles (so upstream sections do
; the right thing) AND our own apply section below enforces the
; final shortcut state either way -- the toggle is never fake.
; When the page was skipped (silent, choice still "") an upstream
; "false"/"0" (e.g. from a silent flag upstream parsed) wins over
; our default-on.
; ------------------------------------------------------------------
!macro OxideUiSetUpstreamVar NAME VALUE
  !ifdef OXIDE_UI_HAS_VAR_${NAME}
    StrCpy $${NAME} "${VALUE}"
  !endif
!macroend

!macro OxideUiRespectUpstreamVar NAME TARGET
  !ifdef OXIDE_UI_HAS_VAR_${NAME}
    ${If} $${TARGET} == ""
      ${If} $${NAME} == "false"
      ${OrIf} $${NAME} == "0"
        StrCpy $${TARGET} "0"
      ${EndIf}
    ${EndIf}
  !endif
!macroend

!macro OxideUiSyncUpstreamShortcutVars
  !insertmacro OxideUiRespectUpstreamVar AddDesktopShortcut OxideDesktopShortcut
  !insertmacro OxideUiRespectUpstreamVar DesktopShortcut OxideDesktopShortcut
  !insertmacro OxideUiRespectUpstreamVar CreateDesktopShortcut OxideDesktopShortcut
  !insertmacro OxideUiRespectUpstreamVar AddStartMenuShortcut OxideStartMenuShortcut
  !insertmacro OxideUiRespectUpstreamVar StartMenuShortcut OxideStartMenuShortcut
  !insertmacro OxideUiRespectUpstreamVar CreateStartMenuShortcut OxideStartMenuShortcut
  ${If} $OxideDesktopShortcut == "0"
    !insertmacro OxideUiSetUpstreamVar AddDesktopShortcut 0
    !insertmacro OxideUiSetUpstreamVar DesktopShortcut 0
    !insertmacro OxideUiSetUpstreamVar CreateDesktopShortcut 0
  ${Else}
    !insertmacro OxideUiSetUpstreamVar AddDesktopShortcut 1
    !insertmacro OxideUiSetUpstreamVar DesktopShortcut 1
    !insertmacro OxideUiSetUpstreamVar CreateDesktopShortcut 1
  ${EndIf}
  ${If} $OxideStartMenuShortcut == "0"
    !insertmacro OxideUiSetUpstreamVar AddStartMenuShortcut 0
    !insertmacro OxideUiSetUpstreamVar StartMenuShortcut 0
    !insertmacro OxideUiSetUpstreamVar CreateStartMenuShortcut 0
  ${Else}
    !insertmacro OxideUiSetUpstreamVar AddStartMenuShortcut 1
    !insertmacro OxideUiSetUpstreamVar StartMenuShortcut 1
    !insertmacro OxideUiSetUpstreamVar CreateStartMenuShortcut 1
  ${EndIf}
!macroend

; ------------------------------------------------------------------
; Section bodies (patch-installer.py inserts the Section wrappers
; at the right places in installer.nsi / uninstaller.nsi)
; ------------------------------------------------------------------

; First section: stage lines for the instfiles details list.
!macro OxideUiStageChecking
  DetailPrint "Checking this computer - done"
  DetailPrint "Copying browser files..."
!macroend

; After upstream sections + Tor/Vault native hosts, before
; -InstallEndCleanup: enforce the shortcut choices for real.
; Creates what upstream missed, deletes what the user turned off
; (both known Oxide shortcut names; never touches other apps).
!macro OxideUiApplyShortcuts
  DetailPrint "Shortcuts & default-browser registration..."
  SetShellVarContext current
  !insertmacro OxideUiSyncUpstreamShortcutVars
  StrCpy $OxideUiCtlC "$INSTDIR\oxide.exe"
  ${IfNot} ${FileExists} $OxideUiCtlC
    StrCpy $OxideUiCtlC "$INSTDIR\firefox.exe"
  ${EndIf}
  ${If} $OxideDesktopShortcut == "0"
    Delete "$DESKTOP\Oxide.lnk"
    Delete "$DESKTOP\Oxide Browser.lnk"
  ${ElseIfNot} ${FileExists} "$DESKTOP\Oxide.lnk"
  ${AndIfNot} ${FileExists} "$DESKTOP\Oxide Browser.lnk"
    CreateShortCut "$DESKTOP\Oxide.lnk" $OxideUiCtlC "" $OxideUiCtlC 0
  ${EndIf}
  ${If} $OxideStartMenuShortcut == "0"
    Delete "$SMPROGRAMS\Oxide\Oxide.lnk"
    Delete "$SMPROGRAMS\Oxide\Oxide Private Browsing.lnk"
    Delete "$SMPROGRAMS\Oxide.lnk"
    Delete "$SMPROGRAMS\Oxide Browser.lnk"
    RMDir "$SMPROGRAMS\Oxide"
  ${Else}
    CreateDirectory "$SMPROGRAMS\Oxide"
    ${IfNot} ${FileExists} "$SMPROGRAMS\Oxide\Oxide.lnk"
      CreateShortCut "$SMPROGRAMS\Oxide\Oxide.lnk" $OxideUiCtlC "" $OxideUiCtlC 0
    ${EndIf}
    ${IfNot} ${FileExists} "$SMPROGRAMS\Oxide\Oxide Private Browsing.lnk"
      CreateShortCut "$SMPROGRAMS\Oxide\Oxide Private Browsing.lnk" $OxideUiCtlC "-private-window" $OxideUiCtlC 0
    ${EndIf}
  ${EndIf}
  StrCpy $OxideInstallComplete "1"
!macroend

; Uninstaller, after the upstream Uninstall section: only runs
; when the user explicitly picked Delete everything (never in
; silent mode, where the choice page is skipped and the variable
; stays ""). Deletes Oxide's own data only -- profile under the
; Orin vendor dir, Tor state under %LOCALAPPDATA%\Oxide, Oxide
; HKCU keys. Never %APPDATA%\Mozilla (that could be real Firefox).
; The Credential Manager mirror (generic credential
; "OxideVault/<keyId>") cannot be enumerated/deleted from NSIS;
; its wrapped blob is useless once the profile is gone -- noted
; in the impl REPORT, not hidden.
!macro OxideUiDeleteData
  ${If} $OxideDeleteData == "1"
    DetailPrint "Deleting Oxide data (profile, vault, Tor state)..."
    SetShellVarContext current
    RMDir /r "$APPDATA\Orin\Oxide"
    RMDir /r "$LOCALAPPDATA\Oxide"
    DeleteRegKey HKCU "Software\Orin\Oxide"
    DeleteRegKey HKCU "Software\Mozilla\NativeMessagingHosts\oxide_tor"
    DeleteRegKey HKCU "Software\Mozilla\NativeMessagingHosts\oxide_vault_keychain"
  ${EndIf}
!macroend

; ==================================================================
!ifdef OXIDE_UI_INSTALLER
; ==================================================================

Var OxideUiDesktopBox
Var OxideUiStartMenuBox
Var OxideUiDefaultBox

; ---- Step 1: Install (concept image 04) ----
Function OxideUiInstallPage
  !insertmacro OxideUiBeginPage
  !insertmacro OxideUiBrandPanel "Oxide Browser" "Private by design. No account, no AI, no telemetry - your data stays on this computer."
  !insertmacro OxideUiSegments 1
  !insertmacro OxideUiHeading "Install Oxide" "One click. No admin password, installs only for you."
  !insertmacro OxideUiToggleRow 24% "Desktop shortcut" "" 1 1
  StrCpy $OxideUiDesktopBox $OxideUiCtlB
  !insertmacro OxideUiToggleDesc 30% "Add Oxide to your desktop"
  !insertmacro OxideUiToggleRow 38% "Start menu" "" 1 1
  StrCpy $OxideUiStartMenuBox $OxideUiCtlB
  !insertmacro OxideUiToggleDesc 44% "Oxide + Oxide Private Browsing"
  ; Import is asked on first launch (onboarding owns it): shown
  ; off + disabled rather than a toggle that does nothing.
  !insertmacro OxideUiToggleRow 52% "Import from another browser" "" 0 0
  !insertmacro OxideUiToggleDesc 58% "Bookmarks & history - asked on first launch"
  ${NSD_CreateLabel} 38% 66% 44% 12u "Installs to  $INSTDIR"
  Pop $OxideUiPathLabel
  SetCtlColors $OxideUiPathLabel ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiPathLabel ${WM_SETFONT} $OxideUiFontSmall 1
  ${NSD_CreateButton} 84% 65% 12% 14u "Change"
  Pop $OxideUiCtlA
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
  ${NSD_OnClick} $OxideUiCtlA OxideUiChangePath
  !insertmacro OxideUiButtons "Install" OxideUiInstallClicked "Cancel" OxideUiCancelClicked
  ${NSD_CreateLabel} 38% 90% 58% 24u "By installing you agree to the MIT No Claude License. Beta, unsigned - Windows may show $\"Unknown publisher$\"."
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
  nsDialogs::Show
FunctionEnd

Function OxideUiChangePath
  nsDialogs::SelectFolderDialog "Choose where Oxide is installed" $INSTDIR
  Pop $0
  ${If} $0 != error
  ${AndIf} $0 != ""
    StrCpy $INSTDIR $0
    ; Like the stock directory page: install into an Oxide folder
    ; under the picked folder unless it already ends in \Oxide.
    StrLen $1 $INSTDIR
    ${If} $1 > 6
      IntOp $1 $1 - 6
      StrCpy $2 $INSTDIR 6 $1
    ${Else}
      StrCpy $2 ""
    ${EndIf}
    ${If} $2 != "\Oxide"
      StrCpy $INSTDIR "$INSTDIR\Oxide"
    ${EndIf}
    SendMessage $OxideUiPathLabel ${WM_SETTEXT} 0 "STR:Installs to  $INSTDIR"
  ${EndIf}
FunctionEnd

Function OxideUiInstallClicked
  !insertmacro OxideUiAdvance
FunctionEnd

Function OxideUiCancelClicked
  ; Nothing installed yet: quit cleanly, no abort prompt, no page.
  Quit
FunctionEnd

Function OxideUiInstallLeave
  ${NSD_GetState} $OxideUiDesktopBox $0
  ${If} $0 == ${BST_CHECKED}
    StrCpy $OxideDesktopShortcut "1"
  ${Else}
    StrCpy $OxideDesktopShortcut "0"
  ${EndIf}
  ${NSD_GetState} $OxideUiStartMenuBox $0
  ${If} $0 == ${BST_CHECKED}
    StrCpy $OxideStartMenuShortcut "1"
  ${Else}
    StrCpy $OxideStartMenuShortcut "0"
  ${EndIf}
  !insertmacro OxideUiSyncUpstreamShortcutVars
  ${If} $INSTDIR == ""
    MessageBox MB_OK|MB_ICONEXCLAMATION "Choose a folder to install Oxide in first."
    Abort
  ${EndIf}
  !insertmacro OxideUiRestoreButtons
FunctionEnd

; ---- Step 3: Done (concept image 06) ----
; Step 2 is the instfiles page between here and step 1: real
; progress bar + stage DetailPrint lines, Cancel stays available
; there (NSIS may leave a partial install if cancelled mid-copy;
; the done page then says so instead of claiming success).
Function OxideUiDonePage
  !insertmacro OxideUiBeginPage
  !insertmacro OxideUiBrandPanel "You are ready" "First launch shows a short setup - theme, Shield, search, import."
  !insertmacro OxideUiSegments 3
  ${If} $OxideInstallComplete == "1"
    !insertmacro OxideUiHeading "Oxide is installed" "Installed for this user only. Nothing was sent anywhere during install."
    !insertmacro OxideUiToggleRow 30% "Make Oxide my default browser" "" 0 1
    StrCpy $OxideUiDefaultBox $OxideUiCtlB
    !insertmacro OxideUiToggleDesc 36% "Opens Windows Settings - you confirm there"
    ; Windows 10/11 block programmatic pinning: disabled + plain
    ; instructions instead of a toggle that fakes it.
    !insertmacro OxideUiToggleRow 44% "Pin to taskbar" "" 0 0
    !insertmacro OxideUiToggleDesc 50% "Right-click Oxide in the Start menu, then Pin to taskbar"
    !insertmacro OxideUiButtons "Launch Oxide" OxideUiLaunchClicked "Close" OxideUiCloseClicked
  ${Else}
    !insertmacro OxideUiHeading "Installation did not finish" "Oxide was not fully installed. Run setup again, or close this window - nothing was sent anywhere."
    StrCpy $OxideUiDefaultBox ""
    ${NSD_CreateButton} 38% 80% 26% 18u "Close"
    Pop $OxideUiCtlA
    SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
    ${NSD_OnClick} $OxideUiCtlA OxideUiCloseClicked
  ${EndIf}
  nsDialogs::Show
FunctionEnd

Function OxideUiLaunchClicked
  StrCpy $OxideLaunchOnFinish "1"
  !insertmacro OxideUiAdvance
FunctionEnd

Function OxideUiCloseClicked
  StrCpy $OxideLaunchOnFinish "0"
  !insertmacro OxideUiAdvance
FunctionEnd

Function OxideUiDoneLeave
  ${If} $OxideUiDefaultBox != ""
    ${NSD_GetState} $OxideUiDefaultBox $0
    ${If} $0 == ${BST_CHECKED}
      StrCpy $OxideMakeDefault "1"
    ${EndIf}
  ${EndIf}
  !insertmacro OxideUiRestoreButtons
  ${If} $OxideMakeDefault == "1"
    ; Never silently set the default: Windows Settings decides.
    ExecShell "open" "ms-settings:defaultapps"
  ${EndIf}
  ${If} $OxideLaunchOnFinish == "1"
  ${AndIf} $OxideInstallComplete == "1"
    StrCpy $0 "$INSTDIR\oxide.exe"
    ${IfNot} ${FileExists} $0
      StrCpy $0 "$INSTDIR\firefox.exe"
    ${EndIf}
    Exec '"$0"'
  ${EndIf}
FunctionEnd

!endif ; OXIDE_UI_INSTALLER

; ==================================================================
!ifdef OXIDE_UI_UNINSTALLER
; ==================================================================

Var OxideUiKeepBox
Var OxideUiDeleteBox

; ---- Uninstall choice (concept image 07): keep data default,
; ---- delete everything explicit, no survey, no web page.
Function un.OxideUiUninstallPage
  !insertmacro OxideUiBeginPage
  !insertmacro OxideUiBrandPanel "Remove Oxide" "Your browsing data stays on this computer unless you choose to delete it."
  !insertmacro OxideUiSegments 1
  !insertmacro OxideUiHeading "Uninstall Oxide?" "The browser and its shortcuts will be removed."
  !insertmacro OxideUiToggleRow 30% "Keep my Oxide data" "" 1 1
  StrCpy $OxideUiKeepBox $OxideUiCtlB
  ${NSD_OnClick} $OxideUiKeepBox un.OxideUiKeepClicked
  !insertmacro OxideUiToggleDesc 36% "Bookmarks, history, passwords, Spaces"
  !insertmacro OxideUiToggleRow 44% "Delete everything" "" 0 1
  StrCpy $OxideUiDeleteBox $OxideUiCtlB
  ${NSD_OnClick} $OxideUiDeleteBox un.OxideUiDeleteClicked
  !insertmacro OxideUiToggleDesc 50% "Profile, vault, Tor state - cannot be undone"
  !insertmacro OxideUiButtons "Uninstall" un.OxideUiUninstallClicked "Keep Oxide" un.OxideUiKeepOxideClicked
  ${NSD_CreateLabel} 38% 90% 58% 12u "No survey, no web page opens."
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
  nsDialogs::Show
FunctionEnd

Function un.OxideUiKeepClicked
  ${NSD_SetState} $OxideUiKeepBox ${BST_CHECKED}
  ${NSD_SetState} $OxideUiDeleteBox ${BST_UNCHECKED}
FunctionEnd

Function un.OxideUiDeleteClicked
  ${NSD_SetState} $OxideUiDeleteBox ${BST_CHECKED}
  ${NSD_SetState} $OxideUiKeepBox ${BST_UNCHECKED}
FunctionEnd

Function un.OxideUiUninstallClicked
  !insertmacro OxideUiAdvance
FunctionEnd

Function un.OxideUiKeepOxideClicked
  Quit
FunctionEnd

Function un.OxideUiUninstallLeave
  ${NSD_GetState} $OxideUiDeleteBox $0
  ${If} $0 == ${BST_CHECKED}
    StrCpy $OxideDeleteData "1"
  ${Else}
    StrCpy $OxideDeleteData "0"
  ${EndIf}
  !insertmacro OxideUiRestoreButtons
FunctionEnd

; ---- Uninstall done: mirror of installer done, plain Close. ----
Function un.OxideUiUninstallDonePage
  !insertmacro OxideUiBeginPage
  !insertmacro OxideUiBrandPanel "Oxide removed" "Thanks for trying Oxide."
  !insertmacro OxideUiSegments 3
  ${If} $OxideDeleteData == "1"
    !insertmacro OxideUiHeading "Oxide is removed" "The browser and your Oxide data on this computer were deleted."
  ${Else}
    !insertmacro OxideUiHeading "Oxide is removed" "Your Oxide data was kept on this computer. Reinstalling Oxide will pick it up again."
  ${EndIf}
  ${NSD_CreateLabel} 38% 44% 58% 12u "No survey, no web page opens."
  Pop $OxideUiCtlA
  SetCtlColors $OxideUiCtlA ${OXIDE_UI_MUTED} ${OXIDE_UI_BG}
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontSmall 1
  ${NSD_CreateButton} 38% 80% 26% 18u "Close"
  Pop $OxideUiCtlA
  SendMessage $OxideUiCtlA ${WM_SETFONT} $OxideUiFontBody 1
  ${NSD_OnClick} $OxideUiCtlA un.OxideUiUninstallCloseClicked
  nsDialogs::Show
FunctionEnd

Function un.OxideUiUninstallCloseClicked
  !insertmacro OxideUiAdvance
FunctionEnd

Function un.OxideUiUninstallDoneLeave
  !insertmacro OxideUiRestoreButtons
FunctionEnd

!endif ; OXIDE_UI_UNINSTALLER

!endif ; OXIDE_INSTALLER_UI_NSH
