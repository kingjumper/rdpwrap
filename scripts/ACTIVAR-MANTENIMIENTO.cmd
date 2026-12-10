@echo off
setlocal
set "RDP_MAINT_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "RDP_MAINT_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%RDP_MAINT_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Enable-AutoMaintenance.ps1" -RunNow
if errorlevel 1 echo ERROR: Lee el mensaje anterior.
pause
