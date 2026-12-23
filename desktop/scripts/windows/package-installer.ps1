# Package Oxide Desktop for Windows: build oxide-app, stage the CEF
# runtime + ui\, optionally Authenticode-sign, and compile the Inno Setup
# installer (packaging\windows\oxide-desktop.iss).
# Platform id in the signed update manifest: windows-x86_64-installer.
# Full runbook: docs\PACKAGING.md. Run on the Windows RDP box, e.g.:
#   powershell -ExecutionPolicy Bypass -File scripts\windows\package-installer.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\windows\package-installer.ps1 -Sign
#
# Signing is env-var driven; no certificate or secret ever lives in the
# repo. Set ONE of:
#   $env:OXIDE_SIGN_CERT_THUMBPRINT  cert already in the user/machine store
#   $env:OXIDE_SIGN_PFX              path to a .pfx (password, if any, in
#                                    $env:OXIDE_SIGN_PFX_PASSWORD)
# Optional: $env:OXIDE_SIGN_TIMESTAMP_URL (default DigiCert RFC3161).
# Without -Sign the installer is unsigned and SmartScreen will warn users;
# with -Sign but no cert configured this script fails loudly.
#
# If Inno Setup (ISCC.exe) is not installed, the staged tree is zipped as
# Oxide-<version>-windows-x86_64.zip instead and a warning is printed -
# install Inno Setup 6 (https://jrsoftware.org/isinfo.php) for the real
# installer. Set OXIDE_REQUIRE_INSTALLER=1 to make that a hard failure.
param(
    [switch]$DebugBuild,          # package target\debug (artifact gets -debug-)
    [switch]$SkipBuild,      # stage the existing binary as-is
    [switch]$Sign,           # Authenticode-sign exe + installer
    [string]$Version,        # default: workspace version from Cargo.toml
    [string]$IsccPath        # default: PATH / standard Inno Setup 6 dirs
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "env.ps1")
$root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path

$profile = "release"
if ($DebugBuild) { $profile = "debug" }
if (-not $Version) {
    $line = Select-String -Path (Join-Path $root "Cargo.toml") `
        -Pattern '^version = "(.+)"' | Select-Object -First 1
    if (-not $line) { throw "version not found in Cargo.toml" }
    $Version = $line.Matches[0].Groups[1].Value
}
$suffix = ""
if ($DebugBuild) { $suffix = "-debug" }
Write-Host "== Oxide Desktop $Version ($profile) Windows packaging =="

# --- Build -----------------------------------------------------------------
if (-not $SkipBuild) {
    $relFlag = @()
    if (-not $DebugBuild) { $relFlag = @("--release") }
    Write-Host "== cargo build -p oxide-app --features cef ($profile) =="
    cargo build -p oxide-app --features cef @relFlag
    if ($LASTEXITCODE -ne 0) { throw "oxide-app build failed" }
}
$outDir = Join-Path $env:CARGO_TARGET_DIR $profile
$exe = Join-Path $outDir "oxide-app.exe"
if (-not (Test-Path $exe)) {
    throw "$exe missing - build first or drop -SkipBuild"
}

# --- Stage runtime + ui ----------------------------------------------------
# CEF runtime list mirrors scripts\windows\build.ps1 - keep in sync.
# cef-dll-sys may stage the files next to the exe already, or leave them in
# the CEF distribution under CEF_PATH; check both, like build.ps1 does.
$stage = Join-Path $env:CARGO_TARGET_DIR "oxide-desktop-windows"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item $exe $stage

$cefFiles = @("libcef.dll", "chrome_elf.dll", "d3dcompiler_47.dll",
              "libEGL.dll", "libGLESv2.dll", "vk_swiftshader.dll",
              "vulkan-1.dll", "chrome_100_percent.pak",
              "chrome_200_percent.pak", "resources.pak", "icudtl.dat",
              "v8_context_snapshot.bin", "snapshot_blob.bin",
              "vk_swiftshader_icd.json")
$cefDist = Get-ChildItem -Path $env:CEF_PATH -Directory -Recurse -Depth 2 `
    -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName "libcef.dll") } |
    Select-Object -First 1
foreach ($f in $cefFiles) {
    $src = Join-Path $outDir $f
    if (-not (Test-Path $src) -and $cefDist) {
        $src = Join-Path $cefDist.FullName $f
    }
    if (Test-Path $src) {
        Copy-Item $src $stage -Force
    } else {
        Write-Warning "optional CEF file not staged (not found): $f"
    }
}
foreach ($f in @("libcef.dll", "chrome_100_percent.pak",
                 "chrome_200_percent.pak", "resources.pak", "icudtl.dat")) {
    if (-not (Test-Path (Join-Path $stage $f))) {
        throw "required CEF runtime file missing from stage: $f"
    }
}
$locales = Join-Path $outDir "locales"
if (-not (Test-Path $locales) -and $cefDist) {
    $locales = Join-Path $cefDist.FullName "locales"
}
if (Test-Path $locales) { Copy-Item $locales $stage -Recurse -Force }
Copy-Item (Join-Path $root "ui") (Join-Path $stage "ui") -Recurse -Force
Copy-Item (Join-Path $root "extensions") (Join-Path $stage "extensions") -Recurse -Force
@("oxide-desktop $Version",
  "profile: $profile",
  "platform: windows-x86_64") |
    Set-Content -Path (Join-Path $stage "VERSION") -Encoding ASCII
$stageSize = (Get-ChildItem $stage -Recurse -File |
    Measure-Object Length -Sum).Sum
Write-Host ("staged {0} ({1:N1} MB)" -f $stage, ($stageSize / 1MB))

# --- Signing ---------------------------------------------------------------
function Find-SignTool {
    $cmd = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $kits = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
    if (Test-Path $kits) {
        $found = Get-ChildItem $kits -Directory |
            Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName "x64\signtool.exe" } |
            Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($found) { return $found }
    }
    return $null
}
function Invoke-Sign($file) {
    $signtool = Find-SignTool
    if (-not $signtool) {
        throw "signtool.exe not found - install the Windows SDK or run from a VS developer shell"
    }
    $ts = $env:OXIDE_SIGN_TIMESTAMP_URL
    if (-not $ts) { $ts = "http://timestamp.digicert.com" }
    $signArgs = @("sign", "/fd", "SHA256", "/tr", $ts, "/td", "SHA256",
                  "/d", "Oxide Desktop")
    if ($env:OXIDE_SIGN_CERT_THUMBPRINT) {
        $signArgs += @("/sha1", $env:OXIDE_SIGN_CERT_THUMBPRINT)
    } elseif ($env:OXIDE_SIGN_PFX) {
        $signArgs += @("/f", $env:OXIDE_SIGN_PFX)
        if ($env:OXIDE_SIGN_PFX_PASSWORD) {
            $signArgs += @("/p", $env:OXIDE_SIGN_PFX_PASSWORD)
        }
    } else {
        throw "-Sign given but neither OXIDE_SIGN_CERT_THUMBPRINT nor OXIDE_SIGN_PFX is set"
    }
    $signArgs += $file
    Write-Host "signing $file"
    & $signtool @signArgs
    if ($LASTEXITCODE -ne 0) { throw "signtool failed for $file" }
    & $signtool verify /pa $file
    if ($LASTEXITCODE -ne 0) { throw "signtool verify failed for $file" }
}
if ($Sign) {
    Invoke-Sign (Join-Path $stage "oxide-app.exe")
} else {
    Write-Warning "unsigned build: SmartScreen will warn users. Use -Sign with a cert for release."
}

# --- Installer (or zip fallback) -------------------------------------------
$dist = Join-Path $env:CARGO_TARGET_DIR "dist"
New-Item -ItemType Directory -Force $dist | Out-Null
if (-not $IsccPath) {
    $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($cmd) { $IsccPath = $cmd.Source }
}
if (-not $IsccPath) {
    foreach ($candidate in @(
            "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
            "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe")) {
        if (Test-Path $candidate) { $IsccPath = $candidate; break }
    }
}

$artifact = $null
if ($IsccPath -and (Test-Path $IsccPath)) {
    $iss = Join-Path $root "packaging\windows\oxide-desktop.iss"
    Write-Host "== ISCC $iss =="
    # The .iss OutputBaseFilename has no -debug marker; debug installers
    # are renamed after compilation so they cannot pass as release.
    & $IsccPath "/DMyAppVersion=$Version" "/DStageDir=$stage" `
        "/DOutputDir=$dist" $iss
    if ($LASTEXITCODE -ne 0) { throw "ISCC failed" }
    $artifact = Join-Path $dist "Oxide-$Version-windows-x86_64-installer.exe"
    if ($DebugBuild) {
        $debugArtifact = Join-Path $dist `
            "Oxide-$Version-debug-windows-x86_64-installer.exe"
        Move-Item $artifact $debugArtifact -Force
        $artifact = $debugArtifact
    }
    if ($Sign) { Invoke-Sign $artifact }
} else {
    Write-Warning "ISCC.exe (Inno Setup 6) not found - falling back to a zip of the staged tree."
    Write-Warning "Install Inno Setup 6 from https://jrsoftware.org/isinfo.php for the real installer."
    $artifact = Join-Path $dist "Oxide-$Version$suffix-windows-x86_64.zip"
    if (Test-Path $artifact) { Remove-Item $artifact -Force }
    Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $artifact
    if ($env:OXIDE_REQUIRE_INSTALLER -eq "1") {
        throw "OXIDE_REQUIRE_INSTALLER=1 and no installer was produced"
    }
}

$hash = (Get-FileHash $artifact -Algorithm SHA256).Hash.ToLower()
"$hash  $(Split-Path $artifact -Leaf)" |
    Set-Content -Path "$artifact.sha256" -Encoding ASCII
$size = (Get-Item $artifact).Length
Write-Host ("artifact: {0} ({1:N1} MB)" -f $artifact, ($size / 1MB))
Write-Host "sha256:   $hash"
