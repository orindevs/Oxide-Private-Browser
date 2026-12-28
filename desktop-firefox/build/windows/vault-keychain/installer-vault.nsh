; Oxide Vault — NSIS installer fragment (include from main script).
; Per-user install (no UAC): host files land in
;   $INSTDIR\vault\oxide_vault_keychain.py / .bat
;   $INSTDIR\vault\python\python.exe   (bundled embeddable Python,
;                                        staged at packaging time)
; and the native-messaging manifest is registered under HKCU —
; the per-user key the browser reads. Without this registration
; the vault helper check fails ("not set up on this computer").
;
; apply-branding.sh stages these files into
; browser/installer/windows/nsis/oxide-vault/ in the ESR tree;
; the File paths below are relative to that staging folder.
; The host is a Python script + launcher, not a compiled binary:
; unsigned, like the installer itself (Unknown publisher).

!ifndef OXIDE_NSIS_DIR
  !define OXIDE_NSIS_DIR "."
!endif
!macro OxideVaultInstall
  SetShellVarContext current
  SetOutPath "$INSTDIR\vault"
  File "${OXIDE_NSIS_DIR}\oxide-vault\oxide_vault_keychain.py"
  File "${OXIDE_NSIS_DIR}\oxide-vault\oxide_vault_keychain.bat"
  ; Bundled embeddable Python if packaging staged it; the .bat
  ; falls back to py/python on PATH and fails plainly otherwise.
  File /nonfatal /r "${OXIDE_NSIS_DIR}\oxide-vault\python\*.*"
  ; Native-messaging manifest with the real absolute launcher
  ; path. JSON needs doubled backslashes.
  ${WordReplace} "$INSTDIR\vault\oxide_vault_keychain.bat" "\" "\\" "+" $0
  FileOpen $1 "$INSTDIR\vault\oxide_vault_keychain.json" w
  FileWrite $1 '{$\r$\n'
  FileWrite $1 '  "name": "oxide_vault_keychain",$\r$\n'
  FileWrite $1 '  "description": "Oxide vault Windows keychain helper (DPAPI)",$\r$\n'
  FileWrite $1 '  "path": "$0",$\r$\n'
  FileWrite $1 '  "type": "stdio",$\r$\n'
  FileWrite $1 '  "allowed_extensions": ["vault@oxide.orin"]$\r$\n'
  FileWrite $1 '}$\r$\n'
  FileClose $1
  WriteRegStr HKCU "Software\Mozilla\NativeMessagingHosts\oxide_vault_keychain" "" \
    "$INSTDIR\vault\oxide_vault_keychain.json"
!macroend

!macro OxideVaultUninstall
  DeleteRegKey HKCU "Software\Mozilla\NativeMessagingHosts\oxide_vault_keychain"
  RMDir /r "$INSTDIR\vault"
  ; The DPAPI-wrapped blob in the profile and the Credential
  ; Manager mirror are user data: removed by turning Unlock
  ; with Windows off / delete-my-data, never silently here.
!macroend
