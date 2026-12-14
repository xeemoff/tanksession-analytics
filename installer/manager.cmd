@echo off
setlocal DisableDelayedExpansion
if not "%~1"=="" goto console
rem Keep interactive PowerShell output for diagnostics. A normal double-click opens just the form.
start "" /min "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0Start-TankSession.ps1" -GraphicalStart
exit /b %ERRORLEVEL%
:console
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Start-TankSession.ps1" %*
set "TANKSESSION_EXIT=%ERRORLEVEL%"
if not "%TANKSESSION_EXIT%"=="0" pause
exit /b %TANKSESSION_EXIT%
