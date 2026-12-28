$ErrorActionPreference='Continue'
$Log='C:\oxide-build\toolchain.log'
function Log($m){ Write-Host $m; Add-Content -Path $Log -Value $m }
Log "=== VERIFY $(Get-Date -Format o) ==="
$env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')+';'+[Environment]::GetEnvironmentVariable('Path','User')
Log "PATH=$env:Path"
foreach($c in 'git','python','py','rustc','cargo','rustup','7z','winget'){ $g=Get-Command $c -ErrorAction SilentlyContinue; Log "$c => $($g.Source)" }
Log "git: $(git --version 2>&1)"
Log "python: $(python --version 2>&1) at $((Get-Command python).Source)"
Log "py list:"; py -0p 2>&1 | ForEach-Object{Log "  $_"}
Log "rustc: $(rustc --version 2>&1)"
Log "cargo: $(cargo --version 2>&1)"
Log "7z:"; & 'C:\Program Files\7-Zip\7z.exe' 2>&1 | Select-Object -First 3 | ForEach-Object{Log "  $_"}
$vswhere='C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
Log "vswhere all:"; & $vswhere -all -products * -format json 2>&1 | ForEach-Object{Log $_}
Log "VS packages (VC/SDK/Clang/CMake):"
& $vswhere -all -products * -requires Microsoft.VisualStudio.Workload.VCTools -property packages 2>$null | Select-String -Pattern 'VC|Windows11SDK|Windows10SDK|Llvm|CMake|MSVC' | ForEach-Object{Log "  $_"}
# cl.exe locations
Get-ChildItem 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC' -Directory -ErrorAction SilentlyContinue | ForEach-Object{ Log "MSVC dir: $($_.FullName)"; $cl=Join-Path $_.FullName 'bin\Hostx64\x64\cl.exe'; Log "  cl exists $(Test-Path $cl) version $((Get-Item $cl -ErrorAction SilentlyContinue).VersionInfo.FileVersion)" }
Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory -ErrorAction SilentlyContinue | ForEach-Object{ $fxc=Join-Path $_.FullName 'x64\fxc.exe'; Log "SDK bin $($_.Name): fxc exists $(Test-Path $fxc) version $((Get-Item $fxc -ErrorAction SilentlyContinue).VersionInfo.FileVersion) path $fxc" }
Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\Include' -Directory -ErrorAction SilentlyContinue | ForEach-Object{ Log "SDK include: $($_.Name)" }
# clang / cmake / ninja in VS
foreach($p in @('C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Tools\Llvm\x64\bin\clang-cl.exe','C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe','C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe')){ Log "$p exists=$(Test-Path $p)"; if(Test-Path $p){ & $p --version 2>&1 | Select-Object -First 2 | ForEach-Object{Log "  $_"} } }
# MozillaBuild
Log "MozillaBuild contents:"; Get-ChildItem C:\mozilla-build | Select-Object -Expand Name | ForEach-Object{Log "  $_"}
foreach($p in @('C:\mozilla-build\start-shell.bat','C:\mozilla-build\msys2\usr\bin\bash.exe','C:\mozilla-build\python3\python3.exe','C:\mozilla-build\python\python.exe')){ Log "$p exists=$(Test-Path $p)" }
if(Test-Path 'C:\mozilla-build\VERSION'){ Log "mozilla-build VERSION: $(Get-Content 'C:\mozilla-build\VERSION' -Raw)" }
Get-ChildItem C:\mozilla-build -Recurse -Depth 2 -Filter 'python*.exe' -ErrorAction SilentlyContinue | ForEach-Object{ Log "moz python: $($_.FullName)"; & $_.FullName --version 2>&1 | ForEach-Object{Log "  $_"} }
# VsDevCmd cl + fxc smoke
Log "--- VsDevCmd smoke ---"
$bat='C:\oxide-build\smoke.bat'
@'
@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\Tools\VsDevCmd.bat" -arch=x64 -host_arch=x64 >nul
echo CL_PATH:
where cl
cl 2>&1 | findstr /C:"Microsoft (R) C/C++"
echo FXC_PATH:
where fxc
fxc /? 2>&1 | findstr /C:"Microsoft (R) Direct3D Shader Compiler"
echo LINK:
where link
echo WindowsSDKVersion=%WindowsSDKVersion%
echo VCToolsVersion=%VCToolsVersion%
mkdir C:\oxide-build\smoke 2>nul
echo int main(){return 42;} > C:\oxide-build\smoke\hello.cpp
cl /nologo /EHsc C:\oxide-build\smoke\hello.cpp /Fe:C:\oxide-build\smoke\hello.exe && C:\oxide-build\smoke\hello.exe & echo hello_exit=%ERRORLEVEL%
'@ | Set-Content $bat -Encoding ASCII
cmd /c $bat 2>&1 | ForEach-Object{Log $_}
Log "diskfree:"; fsutil volume diskfree C: | Select-Object -First 2 | ForEach-Object{Log $_}
Log "=== VERIFY DONE ==="
