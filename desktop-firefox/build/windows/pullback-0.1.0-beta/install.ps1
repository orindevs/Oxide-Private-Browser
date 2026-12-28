$ErrorActionPreference='Continue'
$Log='C:\oxide-build\toolchain.log'
New-Item -ItemType Directory -Force C:\oxide-build | Out-Null
function Log($m){ $line="[$(Get-Date -Format o)] $m"; Write-Host $line; Add-Content -Path $Log -Value $line }
function RunLogged($label, $exe, $argList){
  Log "START $label : $exe $($argList -join ' ')"
  $p=Start-Process -FilePath $exe -ArgumentList $argList -Wait -PassThru -NoNewWindow -RedirectStandardOutput "C:\oxide-build\$label.out.log" -RedirectStandardError "C:\oxide-build\$label.err.log"
  Log "END $label exit=$($p.ExitCode)"
  if(Test-Path "C:\oxide-build\$label.out.log"){ Get-Content "C:\oxide-build\$label.out.log" -Tail 30 | ForEach-Object { Add-Content $Log "  $_"; Write-Host "  $_" } }
  if(Test-Path "C:\oxide-build\$label.err.log"){ Get-Content "C:\oxide-build\$label.err.log" -Tail 30 | ForEach-Object { Add-Content $Log "  ERR $_"; Write-Host "  ERR $_" } }
  return $p.ExitCode
}
Log "=== Oxide Windows toolchain install start ==="
Log "OS: $((Get-CimInstance Win32_OperatingSystem).Caption) $((Get-CimInstance Win32_OperatingSystem).Version) build $((Get-CimInstance Win32_OperatingSystem).BuildNumber)"
Log "RAM bytes: $((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory)"
Log "winget: $(winget --version 2>&1)"
# long paths (Firefox source)
try{ New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name LongPathsEnabled -Value 1 -PropertyType DWord -Force | Out-Null; Log "LongPathsEnabled=1" }catch{ Log "LongPaths failed $_" }

$wingetCommon=@('--silent','--accept-package-agreements','--accept-source-agreements','--disable-interactivity','--source','winget')
RunLogged 'winget-git' 'winget.exe' (@('install','--id','Git.Git','--exact','--scope','machine')+$wingetCommon)
RunLogged 'winget-7zip' 'winget.exe' (@('install','--id','7zip.7zip','--exact','--scope','machine')+$wingetCommon)
RunLogged 'winget-python312' 'winget.exe' (@('install','--id','Python.Python.3.12','--exact','--scope','machine')+$wingetCommon)
RunLogged 'winget-rustup' 'winget.exe' (@('install','--id','Rustlang.Rustup','--exact')+$wingetCommon)

# MozillaBuild 4.2.1 official
if(-not (Test-Path 'C:\mozilla-build\start-shell.bat')){
  $mb='C:\oxide-build\MozillaBuildSetup-4.2.1.exe'
  if(-not (Test-Path $mb)){ Log "Downloading MozillaBuild 4.2.1"; Invoke-WebRequest -Uri 'https://ftp.mozilla.org/pub/mozilla/libraries/win32/MozillaBuildSetup-4.2.1.exe' -OutFile $mb -UseBasicParsing; Log "MozillaBuild downloaded $((Get-Item $mb).Length) bytes" }
  RunLogged 'mozillabuild' $mb @('/S')
} else { Log "MozillaBuild already present" }
Log "MozillaBuild start-shell exists: $(Test-Path 'C:\mozilla-build\start-shell.bat')"

# VS2022 Build Tools direct bootstrapper
$vswhere='C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
$vsInstalled=$false
if(Test-Path $vswhere){ $inst=& $vswhere -products * -format json 2>$null | ConvertFrom-Json; if($inst){ $vsInstalled=$true; Log "VS already: $($inst.installationVersion) $($inst.installationPath)" } }
if(-not $vsInstalled){
  $vsboot='C:\oxide-build\vs_BuildTools.exe'
  Log "Downloading VS2022 BuildTools bootstrapper"
  Invoke-WebRequest -Uri 'https://aka.ms/vs/17/release/vs_BuildTools.exe' -OutFile $vsboot -UseBasicParsing
  Log "VS bootstrapper $((Get-Item $vsboot).Length) bytes, version $((Get-Item $vsboot).VersionInfo.FileVersion)"
  $vsArgs=@('--quiet','--wait','--norestart','--nocache',
    '--add','Microsoft.VisualStudio.Workload.VCTools',
    '--add','Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
    '--add','Microsoft.VisualStudio.Component.Windows11SDK.22621',
    '--add','Microsoft.VisualStudio.Component.Windows11SDK.26100',
    '--add','Microsoft.VisualStudio.Component.VC.Llvm.Clang',
    '--add','Microsoft.VisualStudio.Component.VC.Llvm.ClangToolset',
    '--add','Microsoft.VisualStudio.Component.VC.CMake.Project',
    '--includeRecommended')
  RunLogged 'vs-buildtools' $vsboot $vsArgs
} 

# Refresh PATH
$env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')+';'+[Environment]::GetEnvironmentVariable('Path','User')
Log "PATH refreshed"

# Rust default stable
$rustup="$env:USERPROFILE\.cargo\bin\rustup.exe"
if(-not (Test-Path $rustup)){ $rustup=(Get-Command rustup -ErrorAction SilentlyContinue).Source }
if($rustup -and (Test-Path $rustup)){ RunLogged 'rustup-default' $rustup @('default','stable'); RunLogged 'rustup-show' $rustup @('show') } else { Log "rustup not found" }

# git longpaths
$git='C:\Program Files\Git\cmd\git.exe'
if(Test-Path $git){ & $git config --system core.longpaths true; Log "git core.longpaths=true" }

Log "=== Oxide Windows toolchain install finished ==="
