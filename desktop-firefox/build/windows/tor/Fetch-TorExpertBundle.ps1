<#
.SYNOPSIS
  Fetch + verify the Tor Expert Bundle for Oxide Desktop (Windows).

.DESCRIPTION
  Downloads tor-expert-bundle-windows-<arch>-<version>.tar.gz from the
  Tor Project's official dist server (dist.torproject.org) over HTTPS,
  verifies it, and lays it out as bundle\ next to this script:

      bundle\tor\tor.exe                  (Tor Project's binary)
      bundle\data\geoip, geoip6
      bundle\tor\pluggable_transports\... (lyrebird: obfs4/snowflake/webtunnel)
      bundle\docs\...                      (licences; debug\ is pruned)
      bundle\VERSION.txt                  (version + source URL)
      bundle\provenance\...               (.asc + sha256sums as fetched)

  Verification, in order; any failure aborts before extraction:
    1. SHA-256 of the archive must match its line in the fetched
       sha256sums-signed-build.txt. Mandatory, no override switch.
    2. OpenPGP: if gpg is available, the .asc signatures of both the
       archive and sha256sums-signed-build.txt are verified against
       your existing keyring. This script never downloads/imports
       keys (no trust-on-first-use): import the Tor Browser signing
       key yourself and check its fingerprint on torproject.org
       first. -RequireGpg makes a missing gpg / failed check fatal;
       without it, a missing gpg is a loud warning.
    3. After extraction, tor.exe's Authenticode signature is
       reported (that signature is the Tor Project's, not Oxide's).
       -RequireAuthenticode makes a non-Valid status fatal.

  This script never runs tor.exe and never makes a Tor connection.
  The bundle is NOT committed to the repo; the installer copies
  bundle\ into the install dir (see installer-tor.nsh).

.EXAMPLE
  .\Fetch-TorExpertBundle.ps1 -Version 14.5.2 -DryRun
  .\Fetch-TorExpertBundle.ps1 -Version 14.5.2 -RequireGpg
  .\Fetch-TorExpertBundle.ps1 -Version 14.5.2 -VerifyOnly
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9]+\.[0-9]+(\.[0-9]+)?([a-z][0-9]*)?$')]
    [string]$Version,

    [ValidateSet('x86_64', 'i686')]
    [string]$Arch = 'x86_64',

    [string]$OutDir = (Join-Path $PSScriptRoot 'bundle'),
    [string]$DownloadDir = (Join-Path $PSScriptRoot 'downloads'),
    [switch]$DryRun,
    [switch]$VerifyOnly,
    [switch]$RequireGpg,
    [switch]$RequireAuthenticode,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$BaseUrl   = "https://dist.torproject.org/torbrowser/$Version"
$Archive   = "tor-expert-bundle-windows-$Arch-$Version.tar.gz"
$SumsFile  = 'sha256sums-signed-build.txt'
$Downloads = @($Archive, "$Archive.asc", $SumsFile, "$SumsFile.asc")

function Fail([string]$Message) { throw "Fetch-TorExpertBundle: $Message" }

# This script recursively deletes $OutDir and the staging dir.
# Refuse anything that could be a drive root, home, the script
# dir itself, or an ancestor of the script dir.
function Assert-SafeDeleteDir([string]$Path, [string]$Label) {
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    $root = [IO.Path]::GetPathRoot($full).TrimEnd('\')
    $home = [IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\')
    $scriptDir = [IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
    if ($full -eq $root -or $full -eq $home -or
        $full -eq $scriptDir -or
        $scriptDir.StartsWith($full + '\',
            [StringComparison]::OrdinalIgnoreCase) -or
        ($full -split '\\').Count -lt 3) {
        Fail "Refusing to recursively delete $Label '$full'."
    }
}
Assert-SafeDeleteDir $OutDir 'OutDir'
Assert-SafeDeleteDir (Join-Path $DownloadDir 'staging') 'staging'
Assert-SafeDeleteDir $DownloadDir 'DownloadDir'

function Get-ExpectedHash([string]$SumsPath, [string]$Name) {
    foreach ($line in Get-Content -LiteralPath $SumsPath) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?\.?/?(.+)$') {
            if ($Matches[2].Trim() -eq $Name) { return $Matches[1].ToLower() }
        }
    }
    return $null
}

function Test-ArchiveHash([string]$ArchivePath, [string]$SumsPath) {
    $expected = Get-ExpectedHash $SumsPath $Archive
    if (-not $expected) {
        Fail "$Archive has no line in $SumsFile - refusing to trust it."
    }
    $actual = (Get-FileHash -LiteralPath $ArchivePath -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) {
        Fail "SHA-256 mismatch for $Archive.`n  expected $expected`n  actual   $actual`n  Delete the download and retry; do not bundle this file."
    }
    Write-Host "SHA-256 OK: $Archive"
}

function Test-GpgSignatures([string]$Dir) {
    $gpg = Get-Command gpg -ErrorAction SilentlyContinue
    if (-not $gpg) {
        if ($RequireGpg) { Fail 'gpg not found and -RequireGpg was given.' }
        Write-Warning 'gpg not found: OpenPGP signatures NOT verified. SHA-256 was still checked against the fetched sums file, but that file itself is then unauthenticated. Install GnuPG, import the Tor Browser signing key (verify its fingerprint on torproject.org), and re-run with -RequireGpg for a release bundle.'
        return
    }
    foreach ($pair in @(@("$Archive.asc", $Archive), @("$SumsFile.asc", $SumsFile))) {
        & $gpg.Source --batch --verify (Join-Path $Dir $pair[0]) (Join-Path $Dir $pair[1])
        if ($LASTEXITCODE -ne 0) {
            Fail "OpenPGP verification failed for $($pair[1]). Do not bundle this download."
        }
        Write-Host "OpenPGP OK: $($pair[1])"
    }
}

# ------------------------------------------------------------------ plan
Write-Host "Tor Expert Bundle $Version ($Arch)"
Write-Host "  source : $BaseUrl/$Archive"
Write-Host "  bundle : $OutDir"
if ($DryRun) {
    Write-Host 'Dry run: would download (HTTPS, dist.torproject.org only):'
    foreach ($name in $Downloads) { Write-Host "  $BaseUrl/$name" }
    Write-Host 'Then: SHA-256 check (mandatory), OpenPGP if gpg present,'
    Write-Host 'extract to bundle\, report tor.exe Authenticode. tor.exe is never run.'
    return
}

$archivePath = Join-Path $DownloadDir $Archive
$sumsPath    = Join-Path $DownloadDir $SumsFile

if ($VerifyOnly) {
    if (-not (Test-Path -LiteralPath $archivePath)) {
        Fail "VerifyOnly: $archivePath not found - nothing to verify offline."
    }
    if (-not (Test-Path -LiteralPath $sumsPath)) {
        Fail "VerifyOnly: $sumsPath not found."
    }
    Test-ArchiveHash $archivePath $sumsPath
    Test-GpgSignatures $DownloadDir
    $torExe = Join-Path $OutDir 'tor\tor.exe'
    if (Test-Path -LiteralPath $torExe) {
        Write-Host "Bundle present: $torExe"
    } else {
        Write-Warning "Archive verified, but no bundle yet at $OutDir (run without -VerifyOnly to extract)."
    }
    return
}

if ((Test-Path -LiteralPath (Join-Path $OutDir 'tor\tor.exe')) -and -not $Force) {
    Fail "Bundle already exists at $OutDir. Re-run with -Force to replace it."
}

# -------------------------------------------------------------- download
New-Item -ItemType Directory -Force -Path $DownloadDir | Out-Null
foreach ($name in $Downloads) {
    $dest = Join-Path $DownloadDir $name
    if ((Test-Path -LiteralPath $dest) -and -not $Force) {
        Write-Host "Already downloaded: $name (use -Force to refetch)"
        continue
    }
    Write-Host "Downloading $BaseUrl/$name"
    Invoke-WebRequest -Uri "$BaseUrl/$name" -OutFile $dest -UseBasicParsing
}

# ---------------------------------------------------------------- verify
Test-ArchiveHash $archivePath $sumsPath
Test-GpgSignatures $DownloadDir

# --------------------------------------------------------------- extract
$tar = Get-Command tar.exe -ErrorAction SilentlyContinue
if (-not $tar) {
    Fail 'tar.exe not found (ships with Windows 10 1803+). Cannot extract safely.'
}
# Refuse archives with absolute or parent-escaping entries.
$entries = & $tar.Source -tzf $archivePath
if ($LASTEXITCODE -ne 0) { Fail 'Could not list archive contents.' }
foreach ($entry in $entries) {
    if ($entry -match '^([a-zA-Z]:|/|\\\\)' -or $entry -match '(^|/)\.\.(/|$)') {
        Fail "Unsafe path in archive: $entry - refusing to extract."
    }
}
# Reject symlink/hardlink entries: a link followed by a file under
# it could write outside the staging dir during extraction.
$listing = & $tar.Source -tvzf $archivePath
if ($LASTEXITCODE -ne 0) { Fail 'Could not list archive contents.' }
foreach ($line in $listing) {
    if ($line -match '^[lh]') {
        Fail "Archive contains a link entry - refusing to extract: $line"
    }
}
$staging = Join-Path $DownloadDir 'staging'
if (Test-Path -LiteralPath $staging) {
    Remove-Item -LiteralPath $staging -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $staging | Out-Null
& $tar.Source -xzf $archivePath -C $staging
if ($LASTEXITCODE -ne 0) { Fail 'Extraction failed.' }

# Expert Bundle layout (verified vs 16.0.4): tor\tor.exe,
# tor\pluggable_transports\lyrebird.exe, data\geoip*, docs\, debug\.
$stagedTor = Join-Path $staging 'tor\tor.exe'
if (-not (Test-Path -LiteralPath $stagedTor)) {
    Fail "Archive did not contain tor\tor.exe - layout changed upstream? Inspect $staging by hand; nothing was bundled."
}
$lyrebird = Join-Path $staging 'tor\pluggable_transports\lyrebird.exe'
if (-not (Test-Path -LiteralPath $lyrebird)) {
    Write-Warning 'Bundle is missing tor\pluggable_transports\lyrebird.exe - bridges (obfs4/snowflake/webtunnel) will refuse to start; direct Tor still works. Check upstream layout before shipping.'
}
foreach ($geo in @('data\geoip', 'data\geoip6')) {
    if (-not (Test-Path -LiteralPath (Join-Path $staging $geo))) {
        Write-Warning "Bundle is missing $geo (Tor still runs; country lookups degrade)."
    }
}

if (Test-Path -LiteralPath $OutDir) {
    Remove-Item -LiteralPath $OutDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Copy-Item -Path (Join-Path $staging '*') -Destination $OutDir -Recurse -Force
Remove-Item -LiteralPath $staging -Recurse -Force
# Prune debug\ (second tor.exe + debug libs): not needed at runtime,
# doubles the Tor footprint and confuses uninstall/taskkill checks.
$debugDir = Join-Path $OutDir 'debug'
if (Test-Path -LiteralPath $debugDir) {
    Remove-Item -LiteralPath $debugDir -Recurse -Force
    Write-Host 'Pruned bundle\debug (not shipped).'
}

$provenance = Join-Path $OutDir 'provenance'
New-Item -ItemType Directory -Force -Path $provenance | Out-Null
foreach ($name in @("$Archive.asc", $SumsFile, "$SumsFile.asc")) {
    Copy-Item -LiteralPath (Join-Path $DownloadDir $name) -Destination $provenance -Force
}
@(
    "Tor Expert Bundle $Version ($Arch)"
    "Source: $BaseUrl/$Archive"
    "Fetched: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss K')"
    'tor.exe is the Tor Project binary, under its own licence and signature.'
) | Set-Content -LiteralPath (Join-Path $OutDir 'VERSION.txt') -Encoding UTF8

# ----------------------------------------------------------- Authenticode
$torExe = Join-Path $OutDir 'tor\tor.exe'
$sig = Get-AuthenticodeSignature -LiteralPath $torExe
Write-Host "tor.exe Authenticode: $($sig.Status)"
if ($sig.SignerCertificate) {
    Write-Host "  signer: $($sig.SignerCertificate.Subject)"
}
if ($sig.Status -ne 'Valid') {
    if ($RequireAuthenticode) {
        Fail 'tor.exe Authenticode signature is not Valid and -RequireAuthenticode was given.'
    }
    Write-Warning 'tor.exe Authenticode is not Valid. That signature (or its absence) is the Tor Project''s, not Oxide''s - check upstream before shipping.'
}
Write-Host "Bundle ready: $OutDir"
Write-Host 'Next: installer copies bundle\ into <install>\tor\ (installer-tor.nsh).'
