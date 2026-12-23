# Phase 1 MVP app test on Windows RDP (interactive session required).
# Builds oxide-app, stages CEF runtime, runs --test-mode
# (onboarding -> home -> Shield test -> bookmark+download -> private
# -> history) and captures screenshots Qasim asked to see.
# Usage: powershell -ExecutionPolicy Bypass -File scripts\windows\run-app-test.ps1
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")
$root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$evidence = Join-Path $root "docs\evidence"
New-Item -ItemType Directory -Force $evidence | Out-Null

Write-Host "== build oxide-app (first run downloads CEF Windows dist) =="
cargo build -p oxide-app --features cef
if ($LASTEXITCODE -ne 0) { throw "oxide-app build failed" }
# Reuse spike staging logic for libcef.dll etc. next to the exe.
& (Join-Path $PSScriptRoot "build.ps1")

$outDir = Join-Path $env:CARGO_TARGET_DIR "debug"
$profile = Join-Path $root "target\oxide-app-test-profile"
if (Test-Path $profile) { Remove-Item $profile -Recurse -Force }
$env:OXIDE_NO_FILTER_UPDATE = "1"  # deterministic test; Phase 2 update proof is run-app-test-phase2.sh (Linux)
$env:OXIDE_SHIELD_EXTRA_RULES = "/ad.js`$script,domain=127.0.0.1"
$log = Join-Path $evidence "phase1-windows.log"
$proc = Start-Process -FilePath (Join-Path $outDir "oxide-app.exe") `
  -ArgumentList @("--test-mode", "--profile", $profile, "--ui-dir", (Join-Path $root "ui")) `
  -RedirectStandardOutput $log -RedirectStandardError "$log.err" -PassThru

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
function Shot($name, $delaySec) {
  Start-Sleep -Seconds $delaySec
  $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $path = Join-Path $evidence "phase1-windows-$name.png"
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
  Write-Host "shot $path"
}
Shot "onboarding" 4
Shot "shield-test" 4
Shot "private" 4
Shot "history" 4
$proc.WaitForExit(30000) | Out-Null
if (-not $proc.HasExited) { $proc.Kill(); Write-Host "app did not exit; killed" }
Write-Host "app exit=$($proc.ExitCode)"
Select-String -Path $log -Pattern "OXIDE-(APP|CEF|SHIELD|DOWNLOAD|TEST|RESULT|REPORT|SERVER)" |
  ForEach-Object { $_.Line }
Get-ChildItem $evidence -Filter "phase1-windows*" | Format-List Name, Length
