$ErrorActionPreference='Continue'
New-Item -ItemType Directory -Force C:\oxide-build | Out-Null
"=== $(Get-Date -Format o) initial check ===" | Tee-Object -Append C:\oxide-build\toolchain.log
try { (Invoke-WebRequest -Uri 'https://ftp.mozilla.org/pub/mozilla/libraries/win32/' -UseBasicParsing -TimeoutSec 30).Links.href | Where-Object { $_ -match 'MozillaBuildSetup' } | Select-Object -Last 20 } catch { "moz listing failed: $_" }
winget search --id Git.Git --exact --accept-source-agreements 2>&1 | Select-Object -Last 5
winget search --id Python.Python.3.12 --exact --accept-source-agreements 2>&1 | Select-Object -Last 5
winget search --id Microsoft.VisualStudio.2022.BuildTools --exact --accept-source-agreements 2>&1 | Select-Object -Last 5
