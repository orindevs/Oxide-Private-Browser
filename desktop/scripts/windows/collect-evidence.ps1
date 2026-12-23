# Bundle Windows spike evidence to bring back to the Linux sandbox.
# Logs + versions only. NEVER credentials, RDP files, cookies, profiles.
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")

$stamp = Get-Date -Format "yyyy-MM-dd"
$stage = Join-Path $env:CARGO_TARGET_DIR "evidence-windows-$stamp"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null

@(
    "date: $(Get-Date -Format o)"
    "os: $((Get-CimInstance Win32_OperatingSystem).Caption)"
    "rustc: $(rustc --version)"
    "cargo: $(cargo --version)"
    "git: $(git rev-parse HEAD 2>$null)"
    "disk free GB: {0:N1}" -f ((Get-PSDrive -Name (Split-Path (Get-Location) -Qualifier).TrimEnd(':')).Free / 1GB)
) | Set-Content (Join-Path $stage "versions.txt")

Get-ChildItem $env:CARGO_TARGET_DIR -Filter "evidence-*-windows.txt" -ErrorAction SilentlyContinue |
    Copy-Item -Destination $stage
$cef = Get-ChildItem $env:CEF_PATH -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
if ($cef) { "cef dir: $($cef.Name)" | Add-Content (Join-Path $stage "versions.txt") }

$zip = "$stage.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path "$stage\*" -DestinationPath $zip
Write-Host "Evidence bundle: $zip"
Get-ChildItem $stage | Format-Table Name, Length
