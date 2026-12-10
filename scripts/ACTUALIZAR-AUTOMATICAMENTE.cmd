@echo off
setlocal
set "RDP_AUTO_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "RDP_AUTO_PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
"%RDP_AUTO_PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0Update-RDPWrapper.ps1" -Apply -GenerateMissing
if errorlevel 1 echo ERROR: Revisa el mensaje anterior antes de cerrar esta ventana.
echo.
pause
