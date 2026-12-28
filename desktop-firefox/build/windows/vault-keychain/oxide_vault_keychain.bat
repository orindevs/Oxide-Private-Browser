@echo off
rem Oxide Vault Windows helper launcher (native-messaging host).
rem Prefers the bundled embeddable Python shipped beside the host,
rem then the Windows py launcher (never bare PATH). Exit code is the
rem host's own; a missing runtime fails plainly (9009), never hangs.
if exist "%~dp0python\python.exe" (
  "%~dp0python\python.exe" "%~dp0oxide_vault_keychain.py" %*
  exit /b %errorlevel%
)
rem No bare PATH lookup (planted py/python must not run as the
rem native host); the py launcher lives in %SystemRoot%.
if exist "%SystemRoot%\py.exe" (
  "%SystemRoot%\py.exe" -3 "%~dp0oxide_vault_keychain.py" %*
  exit /b %errorlevel%
)
exit /b 9009
