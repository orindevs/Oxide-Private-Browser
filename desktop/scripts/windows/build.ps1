# Build + unit tests + CEF runtime staging (Windows).
# Usage: powershell -ExecutionPolicy Bypass -File scripts\windows\build.ps1 [-Release]
param([switch]$Release)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")

$profile = if ($Release) { "release" } else { "debug" }
$relFlag = if ($Release) { @("--release") } else { @() }

Write-Host "== cargo test (core+shield) =="
cargo test -p oxide-core -p oxide-shield
if ($LASTEXITCODE -ne 0) { throw "cargo test failed" }

Write-Host "== shield bench =="
cargo run --release -p oxide-shield --bin shield-bench
if ($LASTEXITCODE -ne 0) { throw "shield-bench failed" }

Write-Host "== CEF spike build ($profile) - first run downloads CEF, be patient =="
$sw = [Diagnostics.Stopwatch]::StartNew()
cargo build -p oxide-cef-spike --features cef @relFlag
if ($LASTEXITCODE -ne 0) { throw "CEF build failed after $($sw.Elapsed)" }
Write-Host "CEF build ok in $($sw.Elapsed)"

# Stage CEF runtime next to the exe (no rpath on Windows).
$outDir = Join-Path $env:CARGO_TARGET_DIR $profile
$cefDist = Get-ChildItem -Path $env:CEF_PATH -Directory -Recurse -Depth 2 |
    Where-Object { Test-Path (Join-Path $_.FullName "libcef.dll") } |
    Select-Object -First 1
if (-not $cefDist) {
    # cef-dll-sys may have placed it under target\<profile>\build\cef-dll-sys-*\out
    $cefDist = Get-ChildItem -Path $outDir -Directory -Recurse -Depth 4 |
        Where-Object { Test-Path (Join-Path $_.FullName "libcef.dll") } |
        Select-Object -First 1
}
if (-not $cefDist) { throw "libcef.dll not found under CEF_PATH or target - check cef-dll-sys output above" }
Write-Host "CEF dist: $($cefDist.FullName)"
foreach ($f in @("libcef.dll","chrome_elf.dll","d3dcompiler_47.dll","libEGL.dll","libGLESv2.dll",
                 "vk_swiftshader.dll","vulkan-1.dll","chrome_100_percent.pak","chrome_200_percent.pak",
                 "resources.pak","icudtl.dat","v8_context_snapshot.bin","snapshot_blob.bin",
                 "vk_swiftshader_icd.json")) {
    $src = Join-Path $cefDist.FullName $f
    if (Test-Path $src) { Copy-Item $src $outDir -Force }
}
$locales = Join-Path $cefDist.FullName "locales"
if (Test-Path $locales) { Copy-Item $locales $outDir -Recurse -Force }
Write-Host "Staged CEF runtime into $outDir"
Get-ChildItem $outDir -Filter "oxide-cef-spike.exe" | Format-List Name, Length, LastWriteTime
