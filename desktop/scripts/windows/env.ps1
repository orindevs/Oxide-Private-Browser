# Oxide Desktop Windows env. Dot-source or run first in each session:
#   . scripts\windows\env.ps1
# Mirrors scripts/env.sh (Linux). CEF_PATH is load-bearing: without it
# cef-dll-sys re-downloads the CEF distribution into target\.
$ErrorActionPreference = "Stop"
$Repo = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
Set-Location $Repo

$env:CARGO_TARGET_DIR = Join-Path $Repo "target"
$env:TMPDIR = Join-Path $Repo "target\tmp"
$env:TEMP = $env:TMPDIR
$env:CEF_PATH = Join-Path $Repo "cef"
New-Item -ItemType Directory -Force -Path $env:TMPDIR, $env:CEF_PATH | Out-Null

Write-Host "== Oxide Desktop Windows env =="
Write-Host "repo: $Repo"
$drive = Get-PSDrive -Name (Split-Path $Repo -Qualifier).TrimEnd(':')
Write-Host ("disk free: {0:N1} GB" -f ($drive.Free / 1GB))
if ($drive.Free -lt 15GB) { Write-Warning "Less than 15 GB free - CEF build may fail. Report before continuing." }
$os = Get-CimInstance Win32_OperatingSystem
Write-Host ("RAM free: {0:N1} GB / {1:N1} GB" -f ($os.FreePhysicalMemory / 1MB), ($os.TotalVisibleMemorySize / 1MB))
Write-Host "OS: $($os.Caption) $($os.Version)"

foreach ($tool in @("cargo", "rustc")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) { Write-Host "$tool`: $(& $tool --version)" }
    else { Write-Warning "$tool not found - install Rust MSVC toolchain (see scripts\windows\README.md)" }
}
$cl = Get-Command cl.exe -ErrorAction SilentlyContinue
if (-not $cl) {
    Write-Warning "cl.exe not on PATH - run from 'x64 Native Tools Command Prompt' or install VS2022 C++ Build Tools. CEF linking needs MSVC."
}
Write-Host "CEF_PATH=$env:CEF_PATH CARGO_TARGET_DIR=$env:CARGO_TARGET_DIR"
