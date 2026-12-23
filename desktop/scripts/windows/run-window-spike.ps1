# Window/Shield/private/Tor/media spike, twice, same profile.
# Run 2 must show: standard cookie persisted, private/Tor still (none),
# Shield blocked=3, media playing, exit 0. Interactive desktop required.
param([string]$Profile = "")
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")
if (-not $Profile) { $Profile = Join-Path $env:CARGO_TARGET_DIR "oxide-profile" }
$exe = Join-Path $env:CARGO_TARGET_DIR "debug\oxide-cef-spike.exe"
if (-not (Test-Path $exe)) { throw "Not built: run scripts\windows\build.ps1 first" }

$env:OXIDE_MEDIA = Join-Path (Get-Location) "spikes\media\test.webm"
if (Test-Path $Profile) { Remove-Item $Profile -Recurse -Force }
$log = Join-Path $env:CARGO_TARGET_DIR "evidence-window-windows.txt"
"window spike $(Get-Date -Format o) profile=$Profile" | Set-Content $log

foreach ($run in 1, 2) {
    Write-Host "===== SPIKE RUN $run profile=$Profile ====="
    $out = & $exe --window --profile $Profile 2>&1 |
        Select-String -Pattern "OXIDE-|ERROR|FATAL" |
        Where-Object { $_ -notmatch "GPU process|gpu_process|SharedImage|Vulkan|dbus" }
    $code = $LASTEXITCODE
    $out | ForEach-Object { $_.Line } | Tee-Object -FilePath $log -Append
    Write-Host "===== run $run exit=$code ====="
    "run $run exit=$code" | Add-Content $log
    if ($code -ne 0) { throw "window spike run $run failed ($code) - see $log" }
}
Write-Host "Evidence: $log"
