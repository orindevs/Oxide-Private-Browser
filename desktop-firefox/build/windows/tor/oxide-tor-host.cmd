@echo off
rem Oxide Tor helper launcher — the browser runs this via native
rem messaging. NOTHING may print to stdout except the protocol.
setlocal
if exist "%~dp0tor\tor.exe" set "OXIDE_TOR_BIN=%~dp0tor\tor.exe"
if exist "%~dp0python\python.exe" (
  "%~dp0python\python.exe" "%~dp0oxide-tor-host.py" %*
  exit /b %ERRORLEVEL%
)
rem No bare PATH lookup: a planted py/python earlier in PATH must
rem not run as the native host. The py launcher lives in Windows.
if exist "%SystemRoot%\py.exe" (
  "%SystemRoot%\py.exe" -3 "%~dp0oxide-tor-host.py" %*
  exit /b %ERRORLEVEL%
)
exit /b 9009
