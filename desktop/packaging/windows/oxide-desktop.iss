; Oxide Desktop - Windows installer (Inno Setup 6).
; Platform id in the signed update manifest: windows-x86_64-installer.
; See docs/PACKAGING.md for the full RDP runbook and signing notes.
;
; Normally driven by scripts\windows\package-installer.ps1, which builds
; oxide-app (release), stages the CEF runtime + ui\ into StageDir, signs
; oxide-app.exe, then invokes ISCC with /D defines. Manual equivalent:
;   ISCC.exe /DMyAppVersion=0.1.0 /DStageDir=C:\oxide-desktop\target\oxide-desktop-windows ^
;            packaging\windows\oxide-desktop.iss
;
; Per-user install (no admin): %LOCALAPPDATA%\Programs\Oxide Desktop.
; The profile is NOT in the install dir and is never deleted on uninstall:
;   %LOCALAPPDATA%\OxideDesktop\profile   (passed via shortcut parameters
;   until oxide-app defaults to a per-OS profile dir itself).

#ifndef MyAppVersion
  #define MyAppVersion "0.1.0"
#endif
#ifndef StageDir
  #define StageDir "..\..\target\oxide-desktop-windows"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\target\dist"
#endif
#define MyAppName "Oxide Desktop"
#define MyAppExeName "oxide-app.exe"
#define MyAppPublisher "Oxide"
; Shortcut arguments: profile + ui live outside/next to the exe. Quotes are
; escaped for Inno's parameter parsing ("" inside a quoted string).
#define AppParams "--profile {localappdata}\OxideDesktop\profile --ui-dir {app}\ui"

[Setup]
; AppId must never change across releases (upgrade/uninstall identity).
AppId={{DD0BB024-79A0-4033-B525-BA534C9341E7}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductName={#MyAppName}
VersionInfoDescription=Oxide Desktop - private, local-first web browser
DefaultDirName={localappdata}\Programs\OxideDesktop
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir={#OutputDir}
; Artifact naming matches the signed-manifest updater (docs/PACKAGING.md).
OutputBaseFilename=Oxide-{#MyAppVersion}-windows-x86_64-installer
SetupIconFile=oxide-desktop.ico
WizardImageFile=wizard-image.bmp
WizardSmallImageFile=wizard-small.bmp
UninstallDisplayIcon={app}\{#MyAppExeName},0
UninstallDisplayName={#MyAppName}
WizardStyle=modern
Compression=lzma2/ultra64
SolidCompression=yes
; Signing: package-installer.ps1 Authenticode-signs oxide-app.exe before
; ISCC and the finished installer after ISCC (env-var cert, never in repo).
; Inno's own SignTool is an alternative if a sign tool is configured in the
; Inno IDE; left commented so an unconfigured RDP box still builds:
;SignTool=oxidesign
;SignedUninstaller=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Additional shortcuts:"
; File/protocol association is deliberately NOT a task yet: registering as
; a default browser needs Capabilities + RegisteredApplications entries and
; the Windows "Default apps" flow, not just .html association. The
; commented [Registry] block below is the starting point for that work.
;Name: "associate"; Description: "Associate .html/.htm files with Oxide Desktop"; GroupDescription: "File associations:"

[Files]
; Staged by package-installer.ps1. CEF runtime list mirrors
; scripts\windows\build.ps1 - keep the two in sync. Optional helpers use
; skipifsourcedoesntexist (snapshot_blob.bin is absent in newer CEF).
Source: "{#StageDir}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\libcef.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\chrome_elf.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\d3dcompiler_47.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\libEGL.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\libGLESv2.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\vk_swiftshader.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\vulkan-1.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\chrome_100_percent.pak"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\chrome_200_percent.pak"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\resources.pak"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\icudtl.dat"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#StageDir}\v8_context_snapshot.bin"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\snapshot_blob.bin"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\vk_swiftshader_icd.json"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#StageDir}\locales\*"; DestDir: "{app}\locales"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\ui\*"; DestDir: "{app}\ui"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\extensions\*"; DestDir: "{app}\extensions"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#StageDir}\VERSION"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Parameters: "{#AppParams}"; WorkingDir: "{app}"; IconFilename: "{app}\{#MyAppExeName}"; Comment: "Private, local-first web browser"
Name: "{group}\Uninstall {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Parameters: "{#AppParams}"; WorkingDir: "{app}"; IconFilename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Parameters: "{#AppParams}"; WorkingDir: "{app}"; Description: "Launch {#MyAppName}"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Only files the app may drop next to the exe. The user profile under
; %LOCALAPPDATA%\OxideDesktop is intentionally preserved across uninstall.
Type: files; Name: "{app}\*.log"

; --- File/protocol association (disabled; see [Tasks] note) ---------------
; Enabling this requires the "associate" task above plus default-browser
; Capabilities registration; do not ship association without that work,
; or Windows will fight the user on every http/https click.
;[Registry]
;Root: HKCU; SubKey: "Software\Classes\.html"; ValueType: string; ValueName: ""; ValueData: "OxideDesktop.html"; Flags: uninsdeletevalue; Tasks: associate
;Root: HKCU; SubKey: "Software\Classes\.htm"; ValueType: string; ValueName: ""; ValueData: "OxideDesktop.html"; Flags: uninsdeletevalue; Tasks: associate
;Root: HKCU; SubKey: "Software\Classes\OxideDesktop.html"; ValueType: string; ValueName: ""; ValueData: "HTML Document"; Flags: uninsdeletekey; Tasks: associate
;Root: HKCU; SubKey: "Software\Classes\OxideDesktop.html\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"; Tasks: associate
;Root: HKCU; SubKey: "Software\Classes\OxideDesktop.html\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" {#AppParams} ""%1"""; Tasks: associate
