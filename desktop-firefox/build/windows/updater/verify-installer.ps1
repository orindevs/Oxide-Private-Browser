# Verify an Oxide Desktop Windows installer before running it.
#
# The browser already checks the installer's SHA-256 against the
# Ed25519-signed update manifest before offering "Run installer".
# This script is the extra Windows-native check chrome JS cannot do:
# Authenticode code-signing status. Until Oxide has a code-signing
# certificate (Microsoft Store MSIX / SignPath / Certum — decision
# owed, no purchase made), installers are unsigned and this script
# will honestly report NotSigned; SmartScreen will warn accordingly.
#
# Usage:  .\verify-installer.ps1 .\oxide-desktop-0.2.0-win64.exe [-Sha256 <hex>]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$Sha256
)
$ErrorActionPreference = "Stop"

if (-not (Test-Path $Path)) { Write-Host "REFUSED: file not found: $Path"; exit 1 }

$hash = (Get-FileHash -Algorithm SHA256 $Path).Hash.ToLowerInvariant()
Write-Host "SHA-256: $hash"
if ($Sha256) {
    if ($hash -ne $Sha256.ToLowerInvariant()) {
        Write-Host "REFUSED: SHA-256 does not match the signed manifest."
        exit 1
    }
    Write-Host "SHA-256 matches the signed manifest."
}

$sig = Get-AuthenticodeSignature $Path
Write-Host "Authenticode status: $($sig.Status)"
if ($sig.SignerCertificate) {
    Write-Host "Signer: $($sig.SignerCertificate.Subject)"
}
if ($sig.Status -eq "Valid") {
    Write-Host "OK: installer is code-signed and valid."
    exit 0
}
Write-Host "NOTE: installer is not Authenticode-signed (expected until a"
Write-Host "code-signing route is chosen). Only run it if the SHA-256 above"
Write-Host "matches the signed Oxide update manifest."
exit 2
