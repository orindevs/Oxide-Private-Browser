# Extensions Chrome-runtime spike, twice, same profile (persistence).
# Then do the manual checklist in spikes\extensions\README.md
# (Web Store uBlock Origin Lite install, popup, options) interactively.
param([string]$Profile = "")
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")
if (-not $Profile) { $Profile = Join-Path $env:CARGO_TARGET_DIR "oxide-ext-profile" }
$exe = Join-Path $env:CARGO_TARGET_DIR "debug\oxide-cef-spike.exe"
if (-not (Test-Path $exe)) { throw "Not built: run scripts\windows\build.ps1 first" }

if (Test-Path $Profile) { Remove-Item $Profile -Recurse -Force }
$log = Join-Path $env:CARGO_TARGET_DIR "evidence-extensions-windows.txt"
"extensions spike $(Get-Date -Format o) profile=$Profile" | Set-Content $log

foreach ($run in 1, 2) {
    Write-Host "===== EXTENSIONS RUN $run profile=$Profile ====="
    $out = & $exe --extensions --profile $Profile 2>&1 |
        Select-String -Pattern "OXIDE-|ERROR|FATAL"
    $code = $LASTEXITCODE
    $out | ForEach-Object { $_.Line } | Tee-Object -FilePath $log -Append
    Write-Host "===== run $run exit=$code ====="
    "run $run exit=$code" | Add-Content $log
    if ($code -ne 0) { Write-Warning "extensions run $run exit=$code - evidence in $log (may be the finding)" }
}
Write-Host "Evidence: $log"
Write-Host "Manual next: spikes\extensions\README.md checklist (Web Store install etc.)"
