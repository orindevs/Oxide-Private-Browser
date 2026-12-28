$ErrorActionPreference='Continue'
$Log='C:\oxide-build\toolchain.log'
function Log($m){ Write-Host $m; Add-Content -Path $Log -Value $m }
Log "=== FINAL FIXUPS $(Get-Date -Format o) ==="
# Add 7-Zip to machine PATH if missing
$mp=[Environment]::GetEnvironmentVariable('Path','Machine')
if($mp -notmatch '7-Zip'){ [Environment]::SetEnvironmentVariable('Path', $mp.TrimEnd(';')+';C:\Program Files\7-Zip','Machine'); Log "Added C:\Program Files\7-Zip to machine PATH" }
$env:Path=[Environment]::GetEnvironmentVariable('Path','Machine')+';'+[Environment]::GetEnvironmentVariable('Path','User')
Log "7z path: $((Get-Command 7z -ErrorAction SilentlyContinue).Source)"; 7z 2>&1 | Select-Object -First 2 | ForEach-Object{Log $_}
Log "CPU: $((Get-CimInstance Win32_Processor).Name) cores=$((Get-CimInstance Win32_Processor).NumberOfCores) logical=$((Get-CimInstance Win32_Processor).NumberOfLogicalProcessors)"
# hello exit code properly
& C:\oxide-build\smoke\hello.exe; Log "hello.exe exit=$LASTEXITCODE (expected 42)"
# VS state packages
$state='C:\ProgramData\Microsoft\VisualStudio\Packages\_Instances\63e67b20\state.json'
if(Test-Path $state){ $j=Get-Content $state -Raw | ConvertFrom-Json; Log "VS selected packages:"; $j.selectedPackages | ForEach-Object{ Log "  $_" } }
# MozillaBuild msys shell check
Log "--- MozillaBuild msys bash ---"
& C:\mozilla-build\msys2\usr\bin\bash.exe -lc 'echo bash=$BASH_VERSION; uname -a; ls /c/mozilla-build/bin 2>/dev/null | head -20; which python3 make hg git 2>/dev/null; /c/mozilla-build/python3/python3.exe --version' 2>&1 | ForEach-Object{Log $_}
# cbindgen via cargo (mach prerequisite, also proves rust+MSVC link)
Log "--- cargo install cbindgen ---"
$env:Path="$env:USERPROFILE\.cargo\bin;"+$env:Path
cargo install cbindgen --locked 2>&1 | Select-Object -Last 5 | ForEach-Object{Log $_}
Log "cbindgen: $(cbindgen --version 2>&1) at $((Get-Command cbindgen -ErrorAction SilentlyContinue).Source)"
Log "rust targets: $(rustup target list --installed 2>&1)"
Log "reboot required check:"; Log "  vswhere isRebootRequired=false (see verify)"
Log "=== FINAL DONE $(Get-Date -Format o) ==="
