; Oxide Tor — NSIS installer fragment (include from the main script).
; Staged by apply-branding.sh into browser/installer/windows/nsis/
; oxide-tor/ (host+cmd+this fragment); bundle\ fetched+verified by
; Fetch-TorExpertBundle.ps1 into oxide-tor/bundle before packaging.
; /nonfatal: a package built without the bundle still installs;
; Tor then reports unavailable honestly instead of failing setup. Install layout:
;   $INSTDIR\tor\tor\tor.exe         (bundle tor\ subdir)
;   $INSTDIR\tor\data\geoip, geoip6   (bundle data\)
;   $INSTDIR\tor\tor\pluggable_transports\lyrebird.exe (bridges)
;   $INSTDIR\tor\oxide-tor-host.py / .cmd / oxide_tor.json
; This matches the host's bundled-layout search
; (<host_dir>\tor\tor.exe; GeoIP at ..\data from tor.exe) and the
; .cmd also sets OXIDE_TOR_BIN explicitly as a belt. If you rename
; folders, update host candidates + .cmd together.
;
; Python runtime: end users may not have Python. Ship an embeddable
; Python (python.org embeddable zip) at $INSTDIR\tor\python\ and the
; .cmd prefers it; "py -3" is only a dev fallback. Compiling the host
; to a single .exe is the alternative — decide before first release
; (build/patches/tor-live.md).

!ifndef OXIDE_NSIS_DIR
  !define OXIDE_NSIS_DIR "."
!endif
!macro OxideTorInstall
  SetOutPath "$INSTDIR\tor"
  File /nonfatal /r "${OXIDE_NSIS_DIR}\oxide-tor\bundle\*.*"
  File "${OXIDE_NSIS_DIR}\oxide-tor\oxide-tor-host.py"
  File "${OXIDE_NSIS_DIR}\oxide-tor\oxide-tor-host.cmd"
  ; Bundled embeddable Python (apply-branding stages it; .cmd
  ; prefers it, py launcher is only a fallback). Without this the
  ; host is dead on PCs with no Python (defect 19/25).
  File /nonfatal /r "${OXIDE_NSIS_DIR}\oxide-tor\python\*.*"
  ; Native-messaging manifest with the real absolute launcher path.
  ; JSON needs doubled backslashes.
  ${WordReplace} "$INSTDIR\tor\oxide-tor-host.cmd" "\" "\\" "+" $0
  FileOpen $1 "$INSTDIR\tor\oxide_tor.json" w
  FileWrite $1 '{$\r$\n'
  FileWrite $1 '  "name": "oxide_tor",$\r$\n'
  FileWrite $1 '  "description": "Oxide Tor helper: starts the bundled Tor process for Oxide Private/Tor tabs.",$\r$\n'
  FileWrite $1 '  "path": "$0",$\r$\n'
  FileWrite $1 '  "type": "stdio",$\r$\n'
  FileWrite $1 '  "allowed_extensions": ["private-tor@oxide.orin"]$\r$\n'
  FileWrite $1 '}$\r$\n'
  FileClose $1
  ; Firefox-family native messaging registration (per-user
  ; install, no UAC: HKCU).
  WriteRegStr HKCU "Software\Mozilla\NativeMessagingHosts\oxide_tor" "" \
    "$INSTDIR\tor\oxide_tor.json"
!macroend

!macro OxideTorUninstall
  ; Stop a running bundled Tor before deleting it. Image-name kill is
  ; blunt; acceptable on uninstall, and the host also stops Tor when
  ; the browser closes (stdin EOF / OwningControllerProcess / job).
  nsExec::ExecToLog 'taskkill /IM tor.exe /F'
  DeleteRegKey HKCU "Software\Mozilla\NativeMessagingHosts\oxide_tor"
  RMDir /r "$INSTDIR\tor"
  ; Per-user Tor state (%LOCALAPPDATA%\Oxide\Tor) is left in place,
  ; like the profile; Burn/delete-data owns wiping it.
!macroend
